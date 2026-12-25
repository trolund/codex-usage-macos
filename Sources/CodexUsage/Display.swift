import Foundation

extension Int {
    var compactTokens: String {
        formatted(.number.notation(.compactName).precision(.significantDigits(1...3)))
    }
}

extension Snapshot {
    var estimate: String {
        guard usage.priced > 0 || usage.total == 0 else { return "Unavailable" }
        if usage.cost > 0 && usage.cost < 0.01 { return "< $0.01" }
        return "≈ $" + usage.cost.formatted(.number.precision(.fractionLength(2)))
    }

    var coverage: String? {
        guard usage.priced < usage.total else { return nil }
        return "\(usage.priced.formatted()) of \(usage.total.formatted()) tokens priced"
    }

    var tooltip: String {
        switch status {
        case .reading: return "Reading Codex sessions…"
        case .inaccessible: return "Can’t read sessions · Click to choose a folder"
        case .ready, .disconnected:
            let label =
                usage.priced == 0 && usage.total > 0 ? "Estimate unavailable" : estimate + " API equivalent"
            let detail = [
                partial ? "Partial data" : nil, coverage, status == .disconnected ? "Watcher offline" : nil,
            ]
            .compactMap { $0 }.joined(separator: " · ")
            return "Today · \(usage.total.compactTokens) tokens · \(label)" + (detail.isEmpty ? "" : "\n" + detail)
        }
    }
}
