import XCTest

@testable import CodexUsage

let stamp = "2026-03-29T00:01:00.123Z"
let now = try! Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(stamp)
let utc: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0)!
    return calendar
}()

func rolloutRecord(_ type: String, _ payload: String, at time: String = stamp) -> String {
    "{\"timestamp\":\"\(time)\",\"type\":\"\(type)\",\"payload\":{\(payload)}}\n"
}

func start(_ id: String = "a", extra: String = "", at time: String = stamp) -> String {
    rolloutRecord("session_meta", "\"id\":\"\(id)\",\"model_provider\":\"openai\"\(extra)", at: time)
        + context("gpt-6.2-sol")
}

func context(_ model: String) -> String {
    rolloutRecord("turn_context", "\"model\":\"\(model)\"")
}

func event(_ input: Int, last: Int? = nil, cached: Int = 0, output: Int = 0, at time: String = stamp) -> String {
    func counters(_ n: Int) -> String {
        "{\"input_tokens\":\(n),\"cached_input_tokens\":\(cached),\"output_tokens\":\(output),\"reasoning_output_tokens\":0}"
    }
    return rolloutRecord(
        "event_msg",
        "\"type\":\"token_count\",\"info\":{\"total_token_usage\":\(counters(input)),\"last_token_usage\":\(counters(last ?? input))}",
        at: time)
}

final class UsageTests: XCTestCase {
    func parse(_ text: String) -> Snapshot {
        var session = Session()
        for line in text.split(separator: "\n") {
            session.ingest(Data(line.utf8), since: Snapshot.cutoff(now, calendar: utc))
        }
        return Snapshot(sessions: [session], now: now, calendar: utc)
    }

    func testRepeatedAndChangedModel() {
        let first = event(100_000)
        let result = parse(start() + first + first + context("gpt-6.3-astra") + event(300_000, last: 200_000))
        XCTAssertEqual(result.usage.total, 300_000)
        XCTAssertEqual(result.usage.cost, 1.8, accuracy: 1e-8)
        XCTAssertEqual(result.minutes.last?.count, 300_000)
        XCTAssertFalse(result.partial)
    }

    func testPricing() {
        let rate = Rate.models["gpt-6.2-sol"]!
        XCTAssertEqual(rate.cost(Tokens(input: 272_000, cached: 20_000, output: 500))!, 0.511, accuracy: 1e-8)
        XCTAssertEqual(rate.cost(Tokens(input: 300_000, cached: 20_000, output: 500))!, 1.1315, accuracy: 1e-8)
        XCTAssertNil(rate.cost(Tokens(input: 10, writes: 1)))
        let result = parse(start() + event(30, cached: 20, output: 5))
        XCTAssertEqual(result.usage.total, 35)
        XCTAssertEqual(result.usage.priced, 35)
        XCTAssertEqual(result.usage.cost, 0.000072, accuracy: 1e-10)
    }

    func testIncompletePricingAndRollback() {
        let result = parse(start() + event(100) + event(10) + context("unsupported") + event(30, last: 20))
        XCTAssertTrue(result.partial)
        XCTAssertEqual(result.usage.total, 120)
        XCTAssertEqual(result.usage.priced, 100)
        XCTAssertTrue(parse(start() + event(2, cached: 10)).partial)
        XCTAssertTrue(parse(start() + "{invalid}").partial)
    }

    func testForkAndSubagent() {
        for key in ["forked_from_id", "parent_thread_id"] {
            let result = parse(start(extra: ",\"\(key)\":\"b\"") + event(500, last: 50) + event(570, last: 70))
            XCTAssertEqual(result.usage.total, 120)
            XCTAssertTrue(result.partial)
        }
    }

    func testMidnightAndEarlierBaseline() {
        let yesterday = "2026-03-28T23:59:30Z"
        let old = "2026-03-26T14:00:00Z"
        let result = parse(
            start(at: old) + event(100, at: old) + event(150, last: 50, at: yesterday) + event(160, last: 10))
        XCTAssertEqual(result.minutes.reduce(0) { $0 + $1.count }, 60)
        XCTAssertEqual(result.hours.first?.count, 10)
        XCTAssertEqual(result.usage.total, 10)
    }

    func testClientMetadataAndRateOnlyUpdates() {
        for source in [#""cli""#, #""vscode""#, #""desktop""#, #"{"subagent":"review"}"#] {
            let metadata = start(extra: ",\"source\":\(source)")
            let rates = rolloutRecord("event_msg", #""type":"token_count","info":null"#)
            let message = rolloutRecord("response_item", #""type":"message","text":"token_count""#)
            let measured = event(90, cached: 70, output: 10)
                .replacingOccurrences(of: "\"reasoning_output_tokens\":0", with: "\"reasoning_output_tokens\":5")
            let data = parse(metadata + rates + message + measured + rates + measured)
            XCTAssertEqual(data.usage.total, 100)
            XCTAssertEqual(data.usage.output, 10)
            XCTAssertEqual(data.usage.priced, 100)
            XCTAssertFalse(data.partial)
        }
    }

    func testOtherProviderAndMixedPricing() {
        let other = start().replacingOccurrences(of: "openai", with: "other")
        XCTAssertEqual(parse(other + event(10)).usage.priced, 0)
        let data = parse(start() + event(10) + event(700_000, last: 20))
        XCTAssertEqual(data.usage.priced, 10)
        XCTAssertEqual(data.usage.total, 700_000)
    }

    func testDaylightSaving() throws {
        var calendar = utc
        calendar.timeZone = TimeZone(identifier: "Europe/Copenhagen")!
        for (day, count) in [("2026-03-29", 23), ("2026-10-25", 25)] {
            let end = try Date.ISO8601FormatStyle().parse(day + "T23:30:00+01:00").addingTimeInterval(
                count == 23 ? -3600 : 0)
            XCTAssertEqual(Snapshot(sessions: [], now: end, calendar: calendar).hours.count, count)
        }
    }
}
