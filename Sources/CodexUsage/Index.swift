import Foundation

private struct Cursor {
    let identity: UInt64
    var offset: UInt64 = 0
    var modified = Date.distantPast
    var session = Session()
    private var tailHash: Int?
    private var skipping = false

    init(identity: UInt64) { self.identity = identity }

    private func fingerprint(_ file: FileHandle) throws -> Int? {
        guard offset > 0 else { return nil }
        let length = min(offset, 128)
        try file.seek(toOffset: offset - length)
        return try file.read(upToCount: Int(length))?.hashValue
    }

    mutating func update(_ url: URL, size: UInt64, cutoff: Date) throws {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        if try size < offset || fingerprint(file) != tailHash { self = Cursor(identity: identity) }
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

/// Confined to the observer's serial queue.
final class UsageIndex {
    let roots: [URL]
    private var files: [URL: Cursor] = [:]
    private var failures = Set<URL>()
    private var accessible = false
    private var scanFailed = false

    init(roots: [URL]) { self.roots = roots.map { $0.resolvingSymlinksInPath() } }

    static func isRollout(_ url: URL) -> Bool {
        url.pathExtension == "jsonl" && url.lastPathComponent.hasPrefix("rollout-")
    }

    func scan(since cutoff: Date) {
        var found = Set<URL>()
        failures.removeAll()
        accessible = false
        scanFailed = false
        for root in roots {
            let manager = FileManager.default
            guard manager.isReadableFile(atPath: root.path) else {
                if manager.fileExists(atPath: root.path) { scanFailed = true }
                continue
            }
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
            for case let url as URL in walker where Self.isRollout(url) {
                guard
                    (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
                        ?? .distantFuture >= cutoff
                else { continue }
                found.insert(url.resolvingSymlinksInPath())
                update(url, since: cutoff)
            }
        }
        files = files.filter { found.contains($0.key) }
    }

    func update(_ url: URL, since cutoff: Date) {
        let url = url.resolvingSymlinksInPath()
        guard Self.isRollout(url), roots.contains(where: { url.path.hasPrefix($0.path + "/") }) else { return }
        failures.remove(url)
        do {
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            guard attributes[.type] as? FileAttributeType == .typeRegular,
                let identity = attributes[.systemFileNumber] as? UInt64,
                let size = attributes[.size] as? UInt64
            else { throw CocoaError(.fileReadUnsupportedScheme) }
            var cursor = files.removeValue(forKey: url) ?? Cursor(identity: identity)
            if identity != cursor.identity { cursor = Cursor(identity: identity) }
            cursor.modified = attributes[.modificationDate] as? Date ?? .distantPast
            try cursor.update(url, size: size, cutoff: cutoff)
            files[url] = cursor
        } catch {
            files[url] = nil
            if (error as NSError).code != NSFileReadNoSuchFileError { failures.insert(url) }
        }
    }

    // A long-running writer can coalesce FSEvents until it closes the log.
    // Keep direct write notifications bounded to the most recently active files.
    var activeFiles: [URL: UInt64] {
        let recent = files.sorted { $0.value.modified > $1.value.modified }.prefix(64)
        return Dictionary(uniqueKeysWithValues: recent.map { ($0.key, $0.value.identity) })
    }

    func snapshot(now: Date, calendar: Calendar) -> Snapshot {
        var unique: [String: Session] = [:]
        var incomplete = scanFailed || !failures.isEmpty
        for cursor in files.values {
            guard let id = cursor.session.id else {
                if cursor.offset > 0 { incomplete = true }
                continue
            }
            // An archived copy can briefly coexist with its original.
            if let other = unique[id] {
                let total = { (s: Session) in s.buckets.values.reduce(0) { $0 + $1.total } }
                if total(other) >= total(cursor.session) { continue }
            }
            unique[id] = cursor.session
        }
        var result = Snapshot(sessions: Array(unique.values), now: now, calendar: calendar, partial: incomplete)
        if !accessible { result.status = .inaccessible }
        return result
    }
}
