import XCTest

@testable import CodexUsage

final class IndexTests: XCTestCase {
    private var folder: URL!
    private var file: URL!
    private var index: UsageIndex!
    private let cutoff = Snapshot.cutoff(now, calendar: utc)

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(
            UUID().uuidString, isDirectory: true
        )
        .resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        file = folder.appendingPathComponent("rollout-sample.jsonl")
        index = UsageIndex(roots: [folder])
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: folder)
    }

    func append(_ text: String) throws {
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(text.utf8))
    }

    var snapshot: Snapshot { index.snapshot(now: now, calendar: utc) }

    func testSplitAppendAndTruncate() throws {
        let line = event(90, last: 40)
        try Data((start() + event(50) + line.prefix(15)).utf8).write(to: file)
        index.scan(since: cutoff)
        XCTAssertEqual(snapshot.usage.total, 50)
        try append(String(line.dropFirst(15)))
        index.update(file, since: cutoff)
        XCTAssertEqual(snapshot.usage.total, 90)
        try Data((start() + event(10)).utf8).write(to: file)
        index.update(file, since: cutoff)
        XCTAssertEqual(snapshot.usage.total, 10)
        try Data((start() + event(20)).utf8).write(to: file, options: .atomic)
        index.scan(since: cutoff)
        XCTAssertEqual(snapshot.usage.total, 20)
    }

    func testArchiveConcurrentAndRestart() throws {
        let archive = folder.appendingPathComponent("archived_sessions")
        try FileManager.default.createDirectory(at: archive, withIntermediateDirectories: true)
        let contents = Data((start() + event(100)).utf8)
        try contents.write(to: file)
        try contents.write(to: archive.appendingPathComponent("rollout-archive.jsonl"))
        try Data((start("child", extra: ",\"parent_thread_id\":\"a\"") + event(50)).utf8)
            .write(to: folder.appendingPathComponent("rollout-child.jsonl"))
        index.scan(since: cutoff)
        XCTAssertEqual(snapshot.sessions, 2)
        XCTAssertEqual(snapshot.usage.total, 150)
        try FileManager.default.moveItem(at: file, to: archive.appendingPathComponent(file.lastPathComponent))
        index.scan(since: cutoff)
        XCTAssertEqual(snapshot.usage.total, 150)
        index = UsageIndex(roots: [folder])
        index.scan(since: cutoff)
        XCTAssertEqual(snapshot.usage.total, 150)
    }

    func testAccessAndLargeRecord() throws {
        index = UsageIndex(roots: [folder.appendingPathComponent("missing")])
        index.scan(since: cutoff)
        XCTAssertEqual(snapshot.status, .inaccessible)
        index = UsageIndex(roots: [folder])
        let junk = String(repeating: "x", count: 3_000_000)
        try Data((start() + junk + "\n" + event(15)).utf8).write(to: file)
        index.scan(since: cutoff)
        XCTAssertTrue(snapshot.partial)
        XCTAssertEqual(snapshot.usage.total, 15)
    }

    func testLiveAppend() throws {
        let ready = expectation(description: "Initial scan")
        let updated = expectation(description: "Live file update")
        ready.assertForOverFulfill = false
        updated.assertForOverFulfill = false
        let time = Date().ISO8601Format()
        try Data(start(at: time).utf8).write(to: file)
        let observer = UsageObserver(roots: [folder]) { snapshot in
            if snapshot.usage.total == 65 { updated.fulfill() } else { ready.fulfill() }
        }
        observer.start()
        defer { observer.stop() }
        wait(for: [ready], timeout: 5)
        let writer = try FileHandle(forWritingTo: file)
        defer { try? writer.close() }
        try writer.seekToEnd()
        try writer.write(contentsOf: Data(event(65, at: time).utf8))
        wait(for: [updated], timeout: 4)
    }

    func testDiscoverNewSessionAndReconcile() throws {
        let ready = expectation(description: "Empty directory")
        let created = expectation(description: "New nested rollout")
        let refreshed = expectation(description: "Reconciled after wake")
        for item in [ready, created, refreshed] { item.assertForOverFulfill = false }
        let time = Date().ISO8601Format()
        let observer = UsageObserver(roots: [folder]) { snapshot in
            switch snapshot.usage.total {
            case 0: ready.fulfill()
            case 65: created.fulfill()
            case 80: refreshed.fulfill()
            default: XCTFail("Unexpected total")
            }
        }
        observer.start()
        defer { observer.stop() }
        wait(for: [ready], timeout: 5)
        let nested = folder.appendingPathComponent("day")
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: false)
        file = nested.appendingPathComponent("rollout-created.jsonl")
        try Data((start(at: time) + event(65, at: time)).utf8).write(to: file)
        wait(for: [created], timeout: 5)
        try append(event(80, last: 15, at: time))
        observer.reconcile()
        wait(for: [refreshed], timeout: 5)
    }
}
