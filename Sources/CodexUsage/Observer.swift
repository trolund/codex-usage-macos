import CoreServices
import Foundation

private final class StreamHandler {
    let receive: (Set<URL>?) -> Void
    init(_ receive: @escaping (Set<URL>?) -> Void) { self.receive = receive }

    static let callback: FSEventStreamCallback = { _, info, count, paths, flags, _ in
        guard let info else { return }
        let handler = Unmanaged<StreamHandler>.fromOpaque(info).takeUnretainedValue()
        let names = paths.assumingMemoryBound(to: UnsafePointer<CChar>.self)
        let rescan = UInt32(
            kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagUserDropped
                | kFSEventStreamEventFlagKernelDropped | kFSEventStreamEventFlagRootChanged
                | kFSEventStreamEventFlagItemIsDir | kFSEventStreamEventFlagItemRenamed)
        var changes = Set<URL>()
        for i in 0..<count {
            if flags[i] & rescan != 0 {
                handler.receive(nil)
                return
            }
            let url = URL(fileURLWithPath: String(cString: names[i]), isDirectory: false)
            if UsageIndex.isRollout(url) { changes.insert(url) }
        }
        if !changes.isEmpty { handler.receive(changes) }
    }
}

final class UsageObserver {
    private let queue = DispatchQueue(label: "CodexUsage.observer", qos: .utility)
    private let publish: (Snapshot) -> Void
    private var index: UsageIndex
    private var stream: FSEventStreamRef?
    private var writes: [URL: (identity: UInt64, source: DispatchSourceFileSystemObject)] = [:]
    private var timer: DispatchSourceTimer?
    private var scheduled = false
    private var changed = Set<URL>()
    private var rescan = false
    private var day: Date?
    private var lastPublish = DispatchTime.now()
    private var stopped = false

    init(roots: [URL], publish: @escaping (Snapshot) -> Void) {
        index = UsageIndex(roots: roots)
        self.publish = publish
    }

    func start() {
        queue.async { [self] in
            guard !self.stopped else { return }
            self.startStream()
            self.refresh(rebuild: true)
            let clock = DispatchSource.makeTimerSource(queue: self.queue)
            let next = Snapshot.minute(Date()).addingTimeInterval(60)
            clock.schedule(
                wallDeadline: .now() + max(0, next.timeIntervalSinceNow), repeating: 60, leeway: .milliseconds(200)
            )
            clock.setEventHandler { [weak self] in self?.enqueue([]) }
            self.timer = clock
            clock.resume()
        }
    }

    func stop() {
        queue.async {
            self.stopped = true
            self.timer?.cancel()
            self.closeStream()
        }
    }

    func reconcile() {
        queue.async {
            guard !self.stopped else { return }
            self.closeStream()
            self.startStream()
            self.index = UsageIndex(roots: self.index.roots)
            self.enqueue(nil)
        }
    }

    private func startStream() {
        let handler = StreamHandler { [weak self] in self?.enqueue($0) }
        var context = FSEventStreamContext(
            version: 0, info: Unmanaged.passUnretained(handler).toOpaque(),
            retain: { info in
                guard let info else { return nil }
                return UnsafeRawPointer(Unmanaged<StreamHandler>.fromOpaque(info).retain().toOpaque())
            },
            release: { info in
                if let info { Unmanaged<StreamHandler>.fromOpaque(info).release() }
            }, copyDescription: nil)
        let flags = UInt32(
            kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagWatchRoot
                | kFSEventStreamCreateFlagNoDefer)
        stream = withExtendedLifetime(handler) {
            FSEventStreamCreate(
                nil, StreamHandler.callback, &context, index.roots.map(\.path) as CFArray,
                FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.4, flags)
        }
        guard let stream else { return }
        FSEventStreamSetDispatchQueue(stream, queue)
        if !FSEventStreamStart(stream) { closeStream() }
    }

    private func observeActiveFiles() {
        let active = index.activeFiles
        for (url, watch) in writes where active[url] != watch.identity {
            watch.source.cancel()
            writes[url] = nil
        }
        for (url, identity) in active where writes[url] == nil {
            let fd = open(url.path, O_EVTONLY | O_CLOEXEC | O_NOFOLLOW)
            guard fd >= 0 else { continue }
            let source = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: fd, eventMask: [.write, .rename, .delete, .revoke], queue: queue)
            source.setEventHandler { [weak self] in self?.enqueue([url]) }
            source.setCancelHandler { close(fd) }
            writes[url] = (identity, source)
            source.resume()
        }
    }

    private func closeStream() {
        for watch in writes.values { watch.source.cancel() }
        writes.removeAll()
        if let stream {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            self.stream = nil
        }
    }

    private func enqueue(_ urls: Set<URL>?) {
        guard !stopped else { return }
        if let urls { changed.formUnion(urls) } else { rescan = true }
        guard !scheduled else { return }
        scheduled = true
        queue.asyncAfter(deadline: max(.now() + 0.1, lastPublish + 1)) {
            guard !self.stopped else { return }
            self.scheduled = false
            self.refresh(rebuild: self.rescan)
        }
    }

    private func refresh(rebuild: Bool) {
        let now = Date()
        let calendar = Calendar.current
        let cutoff = Snapshot.cutoff(now, calendar: calendar)
        let today = calendar.startOfDay(for: now)
        if day != today {
            if day != nil { index = UsageIndex(roots: index.roots) }
            day = today
            index.scan(since: cutoff)
        } else if rebuild {
            index.scan(since: cutoff)
        } else {
            for url in changed { index.update(url, since: cutoff) }
        }
        if rebuild || !changed.isEmpty || writes.isEmpty { observeActiveFiles() }
        rescan = false
        changed.removeAll()
        var snapshot = index.snapshot(now: Date(), calendar: calendar)
        if stream == nil && snapshot.status == .ready { snapshot.status = .disconnected }
        lastPublish = .now()
        publish(snapshot)
    }
}
