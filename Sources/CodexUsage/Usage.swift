import Foundation

struct Tokens: Decodable, Equatable {
    let input: Int
    let cached: Int
    let output: Int
    let writes: Int
    var total: Int { input + output }

    init(input: Int = 0, cached: Int = 0, output: Int = 0, writes: Int = 0) {
        self.input = input
        self.cached = cached
        self.output = output
        self.writes = writes
    }

    private enum Key: String, CodingKey {
        case input = "input_tokens"
        case cached = "cached_input_tokens"
        case output = "output_tokens"
        case writes = "cache_write_input_tokens"
        case total = "total_tokens"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        try self.init(
            input: c.decode(Int.self, forKey: .input),
            cached: c.decode(Int.self, forKey: .cached),
            output: c.decode(Int.self, forKey: .output),
            writes: c.decodeIfPresent(Int.self, forKey: .writes) ?? 0)
        let reported = try c.decodeIfPresent(Int.self, forKey: .total)
        guard isValid, input < 1_000_000_000_000, output < 1_000_000_000_000,
            reported == nil || reported == total
        else {
            throw DecodingError.dataCorruptedError(forKey: .total, in: c, debugDescription: "Invalid usage")
        }
    }

    private var isValid: Bool {
        input >= 0 && output >= 0 && cached >= 0 && cached <= input && writes >= 0 && writes <= input
    }

    func difference(from old: Tokens) -> Tokens? {
        let delta = Tokens(
            input: input - old.input, cached: cached - old.cached,
            output: output - old.output, writes: writes - old.writes)
        return delta.isValid ? delta : nil
    }
}

// USD per million text tokens, Standard, 2026-12-25.
// https://developers.openai.com/api/docs/pricing/
struct Rate: Codable, Equatable {
    let input: Double
    let cached: Double
    let output: Double

    var hasLongTier = true
    static let models: [String: Rate] = [
        "gpt-5.3-codex": Rate(input: 1.75, cached: 0.175, output: 14, hasLongTier: false),
        "gpt-5.4-mini": Rate(input: 0.75, cached: 0.075, output: 4.5, hasLongTier: false),
        "gpt-5.4": Rate(input: 2.5, cached: 0.25, output: 15),
        "gpt-5.5": Rate(input: 5, cached: 0.5, output: 30),
        "gpt-6.3-astra": Rate(input: 8, cached: 0.4, output: 40),
        "gpt-6.2-astra": Rate(input: 8, cached: 0.4, output: 40),
        "gpt-6.2-sol": Rate(input: 2, cached: 0.1, output: 10),
        "gpt-6.1-sol": Rate(input: 2, cached: 0.1, output: 10),
        "gpt-6.1-terra": Rate(input: 1, cached: 0.05, output: 5),
        "gpt-6-luna": Rate(input: 0.1, cached: 0.01, output: 0.5),
    ]

    func cost(_ tokens: Tokens) -> Double? {
        // The logs don't identify the write retention tier.
        guard tokens.writes == 0 else { return nil }
        let long = hasLongTier && tokens.input > 272_000
        let prompt = Double(tokens.input - tokens.cached) * input + Double(tokens.cached) * cached
        return (prompt * (long ? 2 : 1) + Double(tokens.output) * output * (long ? 1.5 : 1)) / 1e6
    }
}

struct Usage {
    var input = 0
    var cached = 0
    var output = 0
    var priced = 0
    var cost = 0.0
    var last: Date?
    var total: Int { input.addingReportingOverflow(output).overflow ? Int.max : input + output }

    /// Reject the whole contribution if any sum cannot be represented, keeping categories consistent.
    @discardableResult
    mutating func add(_ other: Usage) -> Bool {
        let (newInput, inputOverflow) = input.addingReportingOverflow(other.input)
        let (newOutput, outputOverflow) = output.addingReportingOverflow(other.output)
        let (newCached, cachedOverflow) = cached.addingReportingOverflow(other.cached)
        let (newPriced, pricedOverflow) = priced.addingReportingOverflow(other.priced)
        let (total, totalOverflow) = newInput.addingReportingOverflow(newOutput)
        let newCost = cost + other.cost
        guard !inputOverflow, !outputOverflow, !cachedOverflow, !pricedOverflow, !totalOverflow,
            newInput >= 0, newOutput >= 0, newCached >= 0, newCached <= newInput,
            newPriced >= 0, newPriced <= total, newCost.isFinite, newCost >= 0
        else { return false }
        input = newInput
        output = newOutput
        cached = newCached
        priced = newPriced
        cost = newCost
        if let date = other.last, date > (last ?? .distantPast) { last = date }
        return true
    }
}

struct Bucket: Identifiable {
    let id: Date
    var count: Int = 0

    mutating func add(_ amount: Int) -> Bool {
        let (next, overflow) = count.addingReportingOverflow(amount)
        guard !overflow, next >= 0 else { return false }
        count = next
        return true
    }
}

struct Snapshot {
    var usage = Usage()
    var sessions = 0
    var partial = false
    var minutes: [Bucket] = []
    var hours: [Bucket] = []
    var status: Status = .reading

    enum Status {
        case reading, ready, inaccessible, disconnected
    }

    init() {}

    init(sessions logs: [Session], now: Date, calendar: Calendar, partial: Bool = false) {
        status = .ready
        self.partial = partial
        let start = calendar.startOfDay(for: now)
        let minute = Self.minute(now)
        let first = minute.addingTimeInterval(-59 * 60)
        minutes = (0..<60).map { Bucket(id: first.addingTimeInterval(Double($0 * 60))) }
        var hour = start
        while hour <= now {
            hours.append(Bucket(id: hour))
            hour = calendar.dateInterval(of: .hour, for: hour)!.end
        }
        for log in logs {
            self.partial = self.partial || log.partial
            var active = false
            for (time, value) in log.buckets where time <= minute {
                if time >= start {
                    guard usage.add(value) else {
                        self.partial = true
                        continue
                    }
                    if let index = hours.lastIndex(where: { $0.id <= time }), !hours[index].add(value.total) {
                        self.partial = true
                    }
                    active = true
                }
                if time >= first, !minutes[Int(time.timeIntervalSince(first) / 60)].add(value.total) {
                    self.partial = true
                }
            }
            if active { sessions += 1 }
        }
    }

    static func minute(_ date: Date) -> Date {
        Date(timeIntervalSince1970: floor(date.timeIntervalSince1970 / 60) * 60)
    }

    static func cutoff(_ now: Date, calendar: Calendar) -> Date {
        min(calendar.startOfDay(for: now), minute(now).addingTimeInterval(-59 * 60))
    }
}
