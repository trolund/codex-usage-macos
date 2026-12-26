import Darwin
import Foundation

private struct Cursor {
    let identity: FileIdentity
    var offset: UInt64 = 0
    var modified = Date.distantPast
    var session: Session
    private var tailHash: Int?
    private var skipping = false

    init(identity: FileIdentity, rates: [String: Rate]) {
        self.identity = identity
        session = Session(rates: rates)
    }

    private func fingerprint(_ file: FileHandle) throws -> Int? {
        guard offset > 0 else { return nil }
        let length = min(offset, 128)
        try file.seek(toOffset: offset - length)
        return try file.read(upToCount: Int(length))?.hashValue
    }

    mutating func update(_ opened: SessionFile, cutoff: Date, budget: inout UInt64) throws {
        let file = FileHandle(fileDescriptor: opened.descriptor, closeOnDealloc: false)
        let size = opened.size
        if try size < offset || fingerprint(file) != tailHash {
            self = Cursor(identity: identity, rates: session.rates)
        }
        let remaining = size - offset
        guard remaining <= budget else { throw CocoaError(.fileReadTooLarge) }
        budget -= remaining
        modified = opened.modified
        try file.seek(toOffset: offset)
        var pending = Data()
        var position = offset
        // Stop at the observed end even when Codex is continuously appending.
        while position < size {
            guard let block = try file.read(upToCount: Int(min(size - position, 256 * 1024))),
                !block.isEmpty
            else { throw CocoaError(.fileReadUnknown) }
            autoreleasepool {
                var start = block.startIndex
                while start < block.endIndex {
                    let end = block[start...].firstIndex(of: 10) ?? block.endIndex
                    if !skipping {
                        if pending.count + end - start > 2 * 1024 * 1024 {
                            skipping = true
                            pending.removeAll()
                            session.partial = true
                        } else {
                            pending.append(block[start..<end])
                        }
                    }
                    if end != block.endIndex {
                        if !skipping && !pending.isEmpty { session.ingest(pending, since: cutoff) }
                        skipping = false
                        pending.removeAll(keepingCapacity: true)
                    }
                    start = end + 1
                }
            }
            position += UInt64(block.count)
        }
        // Re-read an unfinished record next time rather than keeping its contents.
        offset = position - UInt64(pending.count)
        tailHash = try fingerprint(file)
    }
}

struct IndexLimits {
    var maxFiles = 2_048
    var maxEntries = 100_000
    var maxFileBytes: UInt64 = 512 * 1024 * 1024
    var maxBatchBytes: UInt64 = 1024 * 1024 * 1024
    var maxBuckets = 200_000
}

/// Confined to the observer's serial queue.
final class UsageIndex {
    let roots: [URL]
    let rates: [String: Rate]
    private var files: [URL: Cursor] = [:]
    private var failures = Set<URL>()
    private var accessible = false
    private var scanFailed = false
    private var limited = false
    private let limits: IndexLimits
    private var bucketCount = 0

    init(roots: [URL], limits: IndexLimits = IndexLimits(), rates: [String: Rate] = Rate.models) {
        self.rates = rates
        self.roots = roots.map { URL(fileURLWithPath: SessionFile.canonicalPath($0), isDirectory: true) }
        self.limits = limits
    }

    static func isRollout(_ url: URL) -> Bool {
        url.pathExtension == "jsonl" && url.lastPathComponent.hasPrefix("rollout-")
    }

    func scan(since cutoff: Date) {
        var found = Set<URL>()
        var entries = 0
        failures.removeAll()
        accessible = false
        scanFailed = false
        limited = false
        rootLoop: for root in roots {
            do { close(try SessionFile.openDirectory(root)) } catch {
                if (error as? POSIXError)?.code != .ENOENT { scanFailed = true }
                continue
            }
            let manager = FileManager.default
            guard
                let walker = manager.enumerator(
                    at: root, includingPropertiesForKeys: [.contentModificationDateKey],
                    options: [.skipsHiddenFiles],
                    errorHandler: { [weak self] _, _ in
                        self?.scanFailed = true
                        return true
                    })
            else { continue }
            accessible = true
            for case let url as URL in walker {
                entries += 1
                guard entries <= limits.maxEntries else {
                    limited = true
                    break rootLoop
                }
                guard Self.isRollout(url),
                    (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
                        ?? .distantFuture >= cutoff
                else { continue }
                guard found.count < limits.maxFiles else {
                    limited = true
                    break rootLoop
                }
                found.insert(URL(fileURLWithPath: SessionFile.canonicalPath(url)))
            }
        }
        files = files.filter { found.contains($0.key) }
        bucketCount = files.values.reduce(0) { $0 + $1.session.buckets.count }
        update(found, since: cutoff)
    }

    func update(_ urls: Set<URL>, since cutoff: Date) {
        var budget = limits.maxBatchBytes
        for url in urls { update(url, since: cutoff, budget: &budget) }
    }

    func update(_ url: URL, since cutoff: Date) {
        var budget = limits.maxBatchBytes
        update(url, since: cutoff, budget: &budget)
    }

    private func update(_ candidate: URL, since cutoff: Date, budget: inout UInt64) {
        let url = URL(fileURLWithPath: SessionFile.canonicalPath(candidate))
        guard Self.isRollout(url), roots.contains(where: { url.path.hasPrefix($0.path + "/") }) else { return }
        failures.remove(url)
        let existing = files.removeValue(forKey: url)
        bucketCount -= existing?.session.buckets.count ?? 0
        guard files.count < limits.maxFiles else {
            limited = true
            return
        }
        do {
            let opened = try SessionFile.open(url, within: roots)
            defer { close(opened.descriptor) }
            guard opened.modified >= cutoff else { return }
            guard opened.size <= limits.maxFileBytes else { throw CocoaError(.fileReadTooLarge) }
            var cursor =
                existing.flatMap { $0.identity == opened.identity ? $0 : nil }
                ?? Cursor(identity: opened.identity, rates: rates)
            try cursor.update(opened, cutoff: cutoff, budget: &budget)
            guard cursor.session.buckets.count <= limits.maxBuckets - bucketCount else {
                limited = true
                return
            }
            bucketCount += cursor.session.buckets.count
            files[url] = cursor
        } catch {
            guard (error as? POSIXError)?.code != .ENOENT else { return }
            if failures.count < limits.maxFiles { failures.insert(url) } else { limited = true }
        }
    }

    // A long-running writer can coalesce FSEvents until it closes the log.
    // Keep direct write notifications bounded to the most recently active files.
    var activeFiles: [URL: FileIdentity] {
        let recent = files.sorted { $0.value.modified > $1.value.modified }.prefix(64)
        return Dictionary(uniqueKeysWithValues: recent.map { ($0.key, $0.value.identity) })
    }

    func snapshot(now: Date, calendar: Calendar) -> Snapshot {
        var unique: [String: Session] = [:]
        var incomplete = scanFailed || limited || !failures.isEmpty
        for cursor in files.values {
            guard let id = cursor.session.id else {
                if cursor.offset > 0 { incomplete = true }
                continue
            }
            // An archived copy can briefly coexist with its original.
            if let other = unique[id] {
                let total = { (s: Session) -> Int in
                    s.buckets.values.reduce(0) { sum, usage in
                        let (next, overflow) = sum.addingReportingOverflow(usage.total)
                        return overflow ? Int.max : next
                    }
                }
                if total(other) >= total(cursor.session) { continue }
            }
            unique[id] = cursor.session
        }
        var result = Snapshot(sessions: Array(unique.values), now: now, calendar: calendar, partial: incomplete)
        if !accessible { result.status = .inaccessible }
        return result
    }
}
