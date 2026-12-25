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
    private(set) var id: String?
    private var provider: String?
    private var model: String?
    private var previous: Tokens?
    private var inherited = false
    private var started: Date?
    private(set) var buckets: [Date: Usage] = [:]
    var partial = false

    mutating func ingest(_ line: Data, since cutoff: Date) {
        // Avoid decoding conversation, tool output and other large unrelated payloads.
        let header = line.prefix(256)
        if header.containsText("\"response_item\"") { return }
        if header.containsText("\"event_msg\"") && !header.containsText("\"token_count\"") { return }
        do {
            let record = try JSONDecoder().decode(Record.self, from: line)
            let payload = record.payload
            switch record.type {
            case "session_meta":
                guard let identifier = payload.id, !identifier.isEmpty else {
                    partial = true
                    return
                }
                if id != nil && id != identifier {
                    partial = true
                    return
                }
                id = identifier
                provider = payload.modelProvider
                inherited = payload.forkedFromID != nil || payload.parentThreadID != nil
                started = try Self.timestamp(record.timestamp)
            case "turn_context":
                model = payload.model
            case "event_msg" where payload.type == "token_count":
                guard let info = payload.info else { return }  // Rate-limit-only notification.
                let time = try Self.timestamp(record.timestamp)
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

    private static func timestamp(_ text: String?) throws -> Date {
        let value = text ?? ""
        return try Date.ISO8601FormatStyle(includingFractionalSeconds: value.contains(".")).parse(value)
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
        if provider == "openai", let model, let rate = Rate.models[model],
            delta == info.lastTokenUsage, let cost = rate.cost(delta)
        {
            usage.cost = cost
            usage.priced = delta.total
        }
        buckets[Snapshot.minute(time), default: Usage()].add(usage)
    }
}

extension Data {
    fileprivate func containsText(_ text: String) -> Bool { range(of: Data(text.utf8)) != nil }
}
