import XCTest
@testable import SunPulseClient

/// 0.11.34: a chart that stays on screen is built anew now and then, never while it is being read.
final class ChartUpdatesTests: XCTestCase {
    func testNewChartAfterTheLimit() {
        let u = ChartUpdates()
        let seen = (0..<(3 * ChartUpdates.limit)).map { _ in u.next(hold: false) }
        XCTAssertEqual(seen, [0, 1, 2].flatMap { Array(repeating: $0, count: ChartUpdates.limit) })
    }

    func testNotWhileThePointerIsOnTheChart() {
        let u = ChartUpdates()
        for _ in 0..<(5 * ChartUpdates.limit) { XCTAssertEqual(u.next(hold: true), 0) }
        XCTAssertEqual(u.next(hold: false), 1, "made up for as soon as the pointer has left")
        XCTAssertEqual(u.next(hold: false), 1)
    }
}
