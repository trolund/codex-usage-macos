import SwiftUI
import XCTest

@testable import CodexUsage

final class DisplayTests: XCTestCase {
    func testTooltipAndCoverage() {
        var data = Snapshot(sessions: [], now: now, calendar: utc)
        XCTAssertTrue(data.tooltip.contains(data.estimate))
        XCTAssertNil(data.coverage)
        data.usage = Usage(input: 100, cached: 80, output: 20, priced: 0, cost: 0)
        XCTAssertTrue(data.tooltip.contains("Estimate unavailable"))
        data.usage.priced = 40
        data.usage.cost = 0.0001
        XCTAssertEqual(data.estimate, "< $0.01")
        XCTAssertTrue(data.tooltip.contains("40 of 120 tokens priced"))
        data.partial = true
        data.status = .disconnected
        XCTAssertTrue(data.tooltip.contains("Partial data"))
        XCTAssertTrue(data.tooltip.contains("Watcher offline"))
    }

    @MainActor
    func testWarmLayout() {
        _ = NSApplication.shared
        let state = PanelState()
        var data = Snapshot(sessions: [], now: now, calendar: utc, partial: true)
        data.usage = Usage(
            input: 1_200_000, cached: 880_000, output: 80_000, priced: 1_200_000, cost: 1.528, last: now)
        data.sessions = 7
        for i in data.minutes.indices { data.minutes[i].count = (i % 7) * 2950 }
        state.snapshot = data
        var durations = [TimeInterval]()
        for _ in 0..<6 {
            let start = Date()
            let host = NSHostingController(rootView: UsageView(state: state))
            let size = host.view.fittingSize
            XCTAssertEqual(size.width, 364, accuracy: 1)
            XCTAssertTrue((300...620).contains(size.height))
            durations.append(Date().timeIntervalSince(start))
        }
        print("Warm layout median duration (ms)", durations.dropFirst().sorted()[2] * 1000)
    }
}
