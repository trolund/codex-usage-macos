import Combine
import SwiftUI
import XCTest

@testable import CodexUsage

final class RateUpdatesTests: XCTestCase {
    // Includes an unrelated grouped table and a Fast row with a different price.
    private let document = """
        Above 272,000 input tokens, Long rates apply to all input and output tokens in that request.
        Prices per 1M tokens.
        ### Standard pricing data
        | Model | Short context input | Short context output | Short context cached input | Short context 30m write | Short context 12h write | Long context input | Long context output | Long context cached input | Long context 30m write | Long context 12h write |
        | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
        | gpt-6.3-astra | $8 | $40 | $0.4 | - | - | $16 | $60 | $0.8 | - | - |
        | gpt-6.2-astra | $8 | $40 | $0.4 | - | - | $16 | $60 | $0.8 | - | - |
        | gpt-6.2-sol | $3 | $12 | $0.2 | - | - | $6 | $18 | $0.4 | - | - |
        | gpt-6.1-sol | $2 | $10 | $0.1 | - | - | $4 | $15 | $0.2 | - | - |
        | gpt-6.1-terra | $1 | $5 | $0.05 | - | - | $2 | $7.5 | $0.1 | - | - |
        | gpt-6-luna | $0.1 | $0.5 | $0.01 | - | - | $0.2 | $0.75 | $0.02 | - | - |
        | gpt-5.5 (<272K context length) | $5 | $30 | $0.5 | - | - | $10 | $45 | $1 | - | - |
        | gpt-5.4 (<272K context length) | $2.5 | $15 | $0.25 | - | - | $5 | $22.5 | $0.5 | - | - |

        | Model | Input | Output | Cached input |
        | --- | --- | --- | --- |
        | gpt-5.4-mini | $0.75 | $4.50 | $0.075 |
        | unsupported | $1 | $5 | - |

        Standard
        ### Grouped Pricing Table data
        | Model | Modality | Input | Output | Cached input |

        Standard
        ### Grouped Pricing Table data
        | Category | Model | Input | Output | Cached input | 30m write | 12h write |
        | --- | --- | --- | --- | --- | --- | --- |
        | Codex | gpt-5.3-codex | $1.75 | $14 | $0.175 | - | - |

        Fast
        | Codex | gpt-5.3-codex | $3.50 | $28 | $0.35 |
        """

    func testStandardPricesAndSessionCost() throws {
        let table = try RateTable.parse(document)
        var expected = Rate.models
        expected["gpt-6.2-sol"] = Rate(input: 3, cached: 0.2, output: 12)
        XCTAssertEqual(table.models, expected)
        var session = Session(rates: table.models)
        for line in (start() + event(300_000, cached: 100_000, output: 10_000)).split(separator: "\n") {
            session.ingest(Data(line.utf8), since: Snapshot.cutoff(now, calendar: utc), now: now)
        }
        let usage = Snapshot(sessions: [session], now: now, calendar: utc).usage
        XCTAssertEqual(usage.priced, 310_000)
        XCTAssertEqual(usage.cost, 1.42, accuracy: 1e-8)
    }

    func testRejectsIncompleteOrAmbiguousUpdates() {
        for (original, replacement) in [
            ("Standard pricing", "Fast pricing"), ("1M tokens", "1K tokens"), ("272,000", "128,000"),
            ("gpt-5.4-mini", "missing"), ("gpt-6.2-sol", "gpt-6.1-sol"), ("$18", "$19"),
            ("$0.075", "$nan"), ("$0.075", "$1.00"), ("$0.075", "$-1"), ("$0.075", "-"),
            ("Input | Output", "Output | Input"),
        ] {
            let changed = document.replacingOccurrences(of: original, with: replacement)
            XCTAssertThrowsError(try RateTable.parse(changed), original)
        }
    }

    @MainActor
    func testOptInCacheAndOfflineFallback() async throws {
        let suite = UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let updated = try RateTable.parse(document)
        var attempts = 0
        var changes = 0
        let updates = RateUpdates(defaults: defaults) {
            attempts += 1
            if attempts > 1 { throw URLError(.notConnectedToInternet) }
            return updated
        }
        updates.onChange = { changes += 1 }
        updates.schedule()
        await Task.yield()
        XCTAssertFalse(updates.enabled)
        XCTAssertEqual(attempts, 0)
        XCTAssertEqual(updates.models, Rate.models)

        let finished = expectation(description: "Initial download")
        let observation = updates.$table.compactMap { $0 }.prefix(1).sink { _ in finished.fulfill() }
        defer { observation.cancel() }
        updates.setEnabled(true)
        await fulfillment(of: [finished], timeout: 2)
        XCTAssertEqual(updates.models, updated.models)
        XCTAssertEqual(changes, 1)

        let restored = RateUpdates(defaults: defaults) { throw URLError(.notConnectedToInternet) }
        XCTAssertTrue(restored.enabled)
        XCTAssertEqual(restored.models, updated.models)
        updates.schedule()
        await Task.yield()
        XCTAssertEqual(attempts, 1)
        let offline = expectation(description: "Offline retry")
        let failure = updates.$failed.filter { $0 }.sink { _ in offline.fulfill() }
        defer { failure.cancel() }
        updates.schedule(force: true)
        await fulfillment(of: [offline], timeout: 2)
        XCTAssertEqual(updates.models, updated.models)
        XCTAssertEqual(changes, 1)
        updates.setEnabled(false)
        updates.schedule(force: true)
        await Task.yield()
        XCTAssertEqual(attempts, 2)
        XCTAssertFalse(RateUpdates(defaults: defaults).enabled)
    }

    @MainActor
    func testOverdueCheckAndCancellation() async throws {
        let suite = UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "automaticRateUpdates")
        defaults.set(Date().addingTimeInterval(-86_401), forKey: "lastRateAttempt")
        let started = expectation(description: "Overdue check started at launch")
        let cancelled = expectation(description: "Opting out cancelled the download")
        let result = try RateTable.parse(document)
        let updates = RateUpdates(defaults: defaults) {
            started.fulfill()
            do {
                try await Task.sleep(for: .seconds(30))
            } catch {
                cancelled.fulfill()
            }
            return result
        }
        updates.schedule()
        await fulfillment(of: [started], timeout: 2)
        updates.setEnabled(false)
        await fulfillment(of: [cancelled], timeout: 2)
        XCTAssertFalse(updates.checking)
        XCTAssertNil(updates.table)
        XCTAssertNil(defaults.data(forKey: "standardRates"))
    }

    @MainActor
    func testRatesLayoutAndInvalidCache() {
        _ = NSApplication.shared
        let suite = UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(Data("broken".utf8), forKey: "standardRates")
        let updates = RateUpdates(defaults: defaults)
        XCTAssertNil(updates.table)
        let view = RateDetails(updates: updates).frame(width: 328)
        let host = NSHostingController(rootView: view)
        XCTAssertLessThan(host.view.fittingSize.height, 590)
    }
}
