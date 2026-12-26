import Combine
import Foundation

struct RateTable: Codable {
    let checked: Date
    let models: [String: Rate]

    var isValid: Bool {
        models.keys == Rate.models.keys
            && models.allSatisfy { name, rate in
                rate.hasLongTier == Rate.models[name]?.hasLongTier
                    && [rate.input, rate.output, rate.cached].allSatisfy { $0 > 0 && $0 <= 1_000 }
                    && rate.cached <= rate.input
            }
    }

    // Only consume the documented Standard tables. Reject changes to units, tiers or columns.
    static func parse(_ markdown: String) throws -> RateTable {
        let lines = markdown.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        let invalid = URLError(.cannotParseResponse)
        guard let start = lines.firstIndex(of: "### Standard pricing data"),
            lines[..<start].contains("Prices per 1M tokens."),
            lines[..<start].contains(where: { $0.contains("Above 272,000 input tokens, Long rates apply") })
        else { throw invalid }
        var rows = lines.dropFirst(start + 1)
        var models = [String: Rate]()

        func price(_ cell: String) throws -> Double {
            guard cell.first == "$", let value = Double(cell.dropFirst()), value > 0, value <= 1_000
            else { throw invalid }
            return value
        }

        func readTable(_ header: String, codex: Bool = false) throws {
            guard rows.popFirst() == header, rows.popFirst()?.hasPrefix("| --- |") == true else { throw invalid }
            let width = header.split(separator: "|").count
            while let row = rows.first, row.hasPrefix("|"), !row.hasPrefix("| Model |") {
                rows.removeFirst()
                var cells = row.split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) }
                guard cells.count == width else { throw invalid }
                if codex, cells.removeFirst() != "Codex" { continue }
                let name = cells[0].replacingOccurrences(of: " (<272K context length)", with: "")
                guard let bundled = Rate.models[name] else { continue }
                guard models[name] == nil, bundled.hasLongTier == (cells.count == 11) else { throw invalid }
                let rate = try Rate(
                    input: price(cells[1]), cached: price(cells[3]), output: price(cells[2]),
                    hasLongTier: bundled.hasLongTier)
                if rate.hasLongTier {
                    guard try price(cells[6]) == rate.input * 2,
                        try price(cells[8]) == rate.cached * 2,
                        abs(try price(cells[7]) - rate.output * 1.5) < 1e-10
                    else { throw invalid }
                }
                models[name] = rate
            }
        }

        try readTable(
            "| Model | Short context input | Short context output | Short context cached input | Short context 30m write | Short context 12h write | Long context input | Long context output | Long context cached input | Long context 30m write | Long context 12h write |"
        )
        try readTable("| Model | Input | Output | Cached input |")
        let header = "| Category | Model | Input | Output | Cached input | 30m write | 12h write |"
        guard let grouped = rows.firstIndex(of: header),
            rows[..<grouped].suffix(2) == ["Standard", "### Grouped Pricing Table data"]
        else { throw invalid }
        rows = lines[grouped...]
        try readTable(header, codex: true)
        let table = RateTable(checked: Date(), models: models)
        guard table.isValid else { throw invalid }
        return table
    }
}

private final class PricingRequest: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }

    static func fetch() async throws -> RateTable {
        let url = URL(string: "https://developers.openai.com/api/docs/pricing.md")!
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.timeoutIntervalForResource = 30
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let (bytes, response) = try await session.bytes(from: url, delegate: PricingRequest())
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        var data = Data()
        for try await byte in bytes {
            guard data.count < 512 * 1024 else { throw URLError(.dataLengthExceedsMaximum) }
            data.append(byte)
        }
        guard let text = String(data: data, encoding: .utf8) else { throw URLError(.cannotDecodeContentData) }
        return try RateTable.parse(text)
    }
}

@MainActor
final class RateUpdates: ObservableObject {
    @Published private(set) var enabled: Bool
    @Published private(set) var table: RateTable?
    @Published private(set) var checking = false
    @Published private(set) var failed = false
    var models: [String: Rate] { table?.models ?? Rate.models }
    var onChange: () -> Void = {}

    private let defaults: UserDefaults
    private let fetch: () async throws -> RateTable
    private var task: Task<Void, Never>?
    private static let daily: TimeInterval = 24 * 60 * 60

    init(defaults: UserDefaults = .standard, fetch: @escaping () async throws -> RateTable = PricingRequest.fetch)
    {
        self.defaults = defaults
        self.fetch = fetch
        enabled = defaults.bool(forKey: "automaticRateUpdates")
        if let data = defaults.data(forKey: "standardRates"),
            let saved = try? JSONDecoder().decode(RateTable.self, from: data), saved.isValid
        {
            table = saved
        }
    }

    func setEnabled(_ value: Bool) {
        enabled = value
        defaults.set(value, forKey: "automaticRateUpdates")
        schedule()
    }

    func schedule(force: Bool = false) {
        task?.cancel()
        checking = false
        guard enabled else { return }
        let last = defaults.object(forKey: "lastRateAttempt") as? Date ?? .distantPast
        let elapsed = Date().timeIntervalSince(last)
        let delay = force || elapsed < 0 ? 0 : max(0, Self.daily - elapsed)
        task = Task { [weak self] in
            if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
            while !Task.isCancelled {
                guard self != nil else { return }
                await self?.check()
                try? await Task.sleep(for: .seconds(Self.daily))
            }
        }
    }

    private func check() async {
        checking = true
        defaults.set(Date(), forKey: "lastRateAttempt")
        do {
            let updated = try await fetch()
            try Task.checkCancellation()
            let changed = models != updated.models
            defaults.set(try JSONEncoder().encode(updated), forKey: "standardRates")
            table = updated
            failed = false
            if changed { onChange() }
        } catch {
            if Task.isCancelled { return }
            failed = true
        }
        checking = false
    }
}
