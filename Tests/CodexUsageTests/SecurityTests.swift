import Darwin
import XCTest

@testable import CodexUsage

final class SecurityTests: XCTestCase {
    private var root: URL!
    private let cutoff = Snapshot.cutoff(now, calendar: utc)

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            .resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: root)
    }

    private func writeLog(_ name: String, id: String = "a", count: Int = 20) throws -> URL {
        let url = root.appendingPathComponent(name)
        try Data((start(id) + event(count)).utf8).write(to: url)
        return url
    }

    func testDescriptorIsReadOnlyAndBoundToOriginalFile() throws {
        let file = try writeLog("rollout-original.jsonl")
        let opened = try SessionFile.open(file, within: [root])
        defer { close(opened.descriptor) }
        XCTAssertEqual(opened.size, UInt64((start() + event(20)).utf8.count))
        var byte: UInt8 = 0
        XCTAssertEqual(Darwin.write(opened.descriptor, &byte, 1), -1)
        XCTAssertEqual(errno, EBADF)
        try FileManager.default.moveItem(at: file, to: root.appendingPathComponent("old"))
        XCTAssertEqual(mkfifo(file.path, 0o600), 0)
        XCTAssertThrowsError(try SessionFile.open(file, within: [root]))
        let handle = FileHandle(fileDescriptor: opened.descriptor, closeOnDealloc: false)
        XCTAssertEqual(try handle.readToEnd(), Data((start() + event(20)).utf8))
    }

    func testRejectsSymlinkComponentsAndSpecialFiles() throws {
        let file = try writeLog("rollout-valid.jsonl")
        let link = root.appendingPathComponent("rollout-link.jsonl")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        let nested = root.appendingPathComponent("nested", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: false)
        let alias = root.appendingPathComponent("alias", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: nested)
        let nestedFile = nested.appendingPathComponent("rollout-nested.jsonl")
        try Data((start("b") + event(30)).utf8).write(to: nestedFile)
        XCTAssertThrowsError(try SessionFile.open(link, within: [root]))
        XCTAssertThrowsError(
            try SessionFile.open(alias.appendingPathComponent(nestedFile.lastPathComponent), within: [root]))
        XCTAssertThrowsError(
            try SessionFile.open(alias.appendingPathComponent(nestedFile.lastPathComponent), within: [alias]))
        XCTAssertThrowsError(try SessionFile.open(file, within: [nested]))
        let fifo = root.appendingPathComponent("rollout-pipe.jsonl")
        XCTAssertEqual(mkfifo(fifo.path, 0o600), 0)
        let index = UsageIndex(roots: [root])
        index.scan(since: cutoff)
        let snapshot = index.snapshot(now: now, calendar: utc)
        XCTAssertEqual(snapshot.usage.total, 50)
        XCTAssertTrue(snapshot.partial)
    }

    func testResourceLimitsReportPartial() throws {
        _ = try writeLog("rollout-one.jsonl", id: "one")
        _ = try writeLog("rollout-two.jsonl", id: "two")
        for limits in [
            IndexLimits(maxFiles: 1), IndexLimits(maxEntries: 1), IndexLimits(maxFileBytes: 1),
            IndexLimits(maxBatchBytes: 1), IndexLimits(maxBuckets: 1),
        ] {
            let index = UsageIndex(roots: [root], limits: limits)
            index.scan(since: cutoff)
            let snapshot = index.snapshot(now: now, calendar: utc)
            XCTAssertTrue(snapshot.partial)
            XCTAssertLessThanOrEqual(snapshot.usage.total, 20)
        }
    }

    func testRejectsUnsafeFolderPermissions() throws {
        XCTAssertFalse(SessionFolderPolicy.accepts(root))
        XCTAssertTrue(SessionFolderPolicy.accepts(root.appendingPathComponent("sessions")))
        XCTAssertTrue(SessionFolderPolicy.accepts(root.appendingPathComponent("archived_sessions")))
        XCTAssertFalse(SessionFolderPolicy.accepts(URL(string: "https://example.com/sessions")!))
        XCTAssertThrowsError(try SessionFolderPolicy.validate(root))
        let file = root.appendingPathComponent("sessions")
        try Data().write(to: file)
        XCTAssertThrowsError(try SessionFile.openDirectory(file))
    }

    func testFutureTimestampsDoNotPoisonBaseline() {
        var session = Session()
        let future = now.addingTimeInterval(3600).ISO8601Format()
        for line in (start() + event(100) + event(900, at: future) + event(150, last: 50)).split(separator: "\n") {
            session.ingest(Data(line.utf8), since: cutoff, now: now)
        }
        let result = Snapshot(sessions: [session], now: now, calendar: utc)
        XCTAssertEqual(result.usage.total, 150)
        XCTAssertTrue(result.partial)
    }

    func testRejectsMalformedAndOversizedMetadata() {
        var session = Session()
        for line in (start(String(repeating: "a", count: 257)) + event(Int.max) + "{invalid}\n").split(
            separator: "\n")
        {
            session.ingest(Data(line.utf8), since: cutoff, now: now)
        }
        XCTAssertNil(session.id)
        XCTAssertTrue(session.partial)
        XCTAssertTrue(session.buckets.isEmpty)
    }

    func testAggregateOverflowRejectsWholeContribution() {
        var usage = Usage(input: Int.max - 1, cached: 10, output: 1, priced: 5, cost: 1)
        XCTAssertFalse(usage.add(Usage(input: 1, cached: 1, output: 1, priced: 1, cost: 1)))
        XCTAssertEqual(usage.total, Int.max)
        XCTAssertEqual(usage.cached, 10)
        XCTAssertEqual(usage.cost, 1)
        XCTAssertFalse(usage.add(Usage(cost: .infinity)))
        var bucket = Bucket(id: now, count: Int.max)
        XCTAssertFalse(bucket.add(1))
        XCTAssertEqual(bucket.count, Int.max)
    }
}
