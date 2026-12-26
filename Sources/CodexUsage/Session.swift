import Foundation

private struct Record: Decodable {
    let timestamp: String?
    let type: String
    let payload: Payload
    struct Payload: Decodable {
        enum CodingKeys: String, CodingKey {
            case type, id, model, info
            case modelProvider = "model_provider"
            case forkedFromID = "forked_from_id"
            case parentThreadID = "parent_thread_id"
        }
        let type: String?
        let id: String?
        let model: String?
        let modelProvider: String?
        let forkedFromID: String?
        let parentThreadID: String?
        let info: Info?
    }
    struct Info: Decodable {
        enum CodingKeys: String, CodingKey {
            case totalTokenUsage = "total_token_usage"
            case lastTokenUsage = "last_token_usage"
        }
        let totalTokenUsage: Tokens
        let lastTokenUsage: Tokens?
    }
}

struct Session {
    let rates: [String: Rate]

    init(rates: [String: Rate] = Rate.models) {
        self.rates = rates
    }

    private(set) var id: String?
    private var provider: String?
    private var model: String?
    private var previous: Tokens?
    private var inherited = false
    private var started: Date?
    private(set) var buckets: [Date: Usage] = [:]
    var partial = false

    // Bound the retained metadata and minute buckets independently of JSON line size.
    static let maxBuckets = 2_000
    static let maxMetadataBytes = 256
    static let futureTolerance: TimeInterval = 5 * 60

    mutating func ingest(_ line: Data, since cutoff: Date, now: Date = Date()) {
        // Avoid decoding conversation, tool output and other large unrelated payloads.
        let header = line.prefix(256)
        if header.containsText("\"response_item\"") { return }
        if header.containsText("\"event_msg\"") && !header.containsText("\"token_count\"") { return }
        do {
            let record = try JSONDecoder().decode(Record.self, from: line)
            let payload = record.payload
            switch record.type {
            case "session_meta":
                guard let identifier = payload.id, !identifier.isEmpty,
                    identifier.utf8.count <= Self.maxMetadataBytes,
                    (payload.modelProvider?.utf8.count ?? 0) <= Self.maxMetadataBytes
                else {
                    partial = true
                    return
                }
                if id != nil && id != identifier {
                    partial = true
                    return
                }
                let start = try Self.timestamp(record.timestamp, now: now)
                id = identifier
                provider = payload.modelProvider
                inherited = payload.forkedFromID != nil || payload.parentThreadID != nil
                started = start
            case "turn_context":
                guard (payload.model?.utf8.count ?? 0) <= Self.maxMetadataBytes else {
                    model = nil
                    partial = true
                    return
                }
                model = payload.model
            case "event_msg" where payload.type == "token_count":
                guard let info = payload.info else { return }  // Rate-limit-only notification.
                let time = try Self.timestamp(record.timestamp, now: now)
                if inherited, let started, time < started { return }
                recordUsage(info, at: time, since: cutoff)
            case "compacted", "response_item", "event_msg":
                break
            default:
                partial = true
            }
        } catch {
            partial = true
        }
    }

    private static func timestamp(_ text: String?, now: Date) throws -> Date {
        let value = text ?? ""
        guard value.utf8.count <= 64 else { throw CocoaError(.formatting) }
        let date = try Date.ISO8601FormatStyle(includingFractionalSeconds: value.contains(".")).parse(value)
        guard date <= now.addingTimeInterval(futureTolerance) else { throw CocoaError(.formatting) }
        return date
    }

    private mutating func recordUsage(_ info: Record.Info, at time: Date, since cutoff: Date) {
        let current = info.totalTokenUsage
        let old = previous
        previous = current
        guard time >= cutoff, let started, id != nil else {
            if time >= cutoff { partial = true }
            return
        }
        guard current != old, current.total > 0 else { return }
        let delta: Tokens
        if let old {
            guard let difference = current.difference(from: old) else {
                partial = true
                return
            }
            delta = difference
        } else if info.lastTokenUsage == current
            || (!inherited && started >= cutoff && info.lastTokenUsage == nil)
        {
            delta = current
        } else {
            // A resumed or forked file may begin with a parent or earlier run's totals.
            partial = true
            guard let last = info.lastTokenUsage, current.difference(from: last) != nil else { return }
            delta = last
        }
        guard delta.total > 0 else { return }
        var usage = Usage(input: delta.input, cached: delta.cached, output: delta.output, last: time)
        if provider == "openai", let model, let rate = rates[model],
            delta == info.lastTokenUsage, let cost = rate.cost(delta)
        {
            usage.cost = cost
            usage.priced = delta.total
        }
        let minute = Snapshot.minute(time)
        guard buckets[minute] != nil || buckets.count < Self.maxBuckets else {
            partial = true
            return
        }
        if !buckets[minute, default: Usage()].add(usage) { partial = true }
    }
}

extension Data {
    fileprivate func containsText(_ text: String) -> Bool { range(of: Data(text.utf8)) != nil }
}
