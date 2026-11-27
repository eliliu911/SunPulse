import XCTest
@testable import SunPulseClient

final class ReplayDaysTests: XCTestCase {
    let la = TimeZone(identifier: "America/Los_Angeles")!

    func date(_ s: String, _ h: Int = 12) -> Date {
        var c = Calendar(identifier: .gregorian); c.timeZone = la
        let p = s.split(separator: "-").map { Int($0)! }
        return c.date(from: DateComponents(year: p[0], month: p[1], day: p[2], hour: h))!
    }
    func ts(_ s: String, _ h: Int = 12) -> Int64 { Int64(date(s, h).timeIntervalSince1970) }

    func testRecordedDaysAndRange() {
        let now = date("2026-11-26", 18)
        // Data on 11-20, 11-21 (late evening), 11-23 and today; a future stamp is ignored.
        let d = ReplayDays(timestamps: [ts("2026-11-20"), ts("2026-11-21", 23), ts("2026-11-23", 7), ts("2026-11-23", 8),
                                        ts("2026-11-26", 9), ts("2026-11-28")], now: now, timeZone: la)
        XCTAssertEqual(d.today, "2026-11-26")
        XCTAssertEqual(d.recorded, ["2026-11-20", "2026-11-21", "2026-11-23"])
        XCTAssertEqual(d.first, "2026-11-20")
        XCTAssertTrue(d.isSelectable("2026-11-26"))
        XCTAssertTrue(d.isSelectable("2026-11-21"))
        XCTAssertFalse(d.isSelectable("2026-11-22"))   // no data
        XCTAssertFalse(d.isSelectable("2026-11-19"))   // before the first day
        XCTAssertFalse(d.isSelectable("2026-11-27"))   // future
        XCTAssertFalse(d.isSelectable("2026-11-28"))   // future, even with a stamp
    }

    func testPreviousAndNextSkipGaps() {
        let d = ReplayDays(timestamps: [ts("2026-11-20"), ts("2026-11-23")], now: date("2026-11-26"), timeZone: la)
        XCTAssertEqual(d.previous(before: "2026-11-26"), "2026-11-23")
        XCTAssertEqual(d.previous(before: "2026-11-23"), "2026-11-20")
        XCTAssertNil(d.previous(before: "2026-11-20"))
        XCTAssertEqual(d.next(after: "2026-11-20"), "2026-11-23")
        XCTAssertEqual(d.next(after: "2026-11-23"), "2026-11-26")
        XCTAssertNil(d.next(after: "2026-11-26"))
    }

    func testNoHistoryOnlyToday() {
        let d = ReplayDays(timestamps: [], now: date("2026-11-26"), timeZone: la)
        XCTAssertEqual(d.first, "2026-11-26")
        XCTAssertNil(d.previous(before: "2026-11-26"))
        XCTAssertNil(d.next(after: "2026-11-26"))
    }

    func testDayWindowsIncludingDST() {
        let now = date("2026-11-26", 18)
        let w = ReplayDays.window(day: "2026-11-25", now: now, timeZone: la)!
        XCTAssertFalse(w.isToday)
        XCTAssertEqual(w.start, date("2026-11-25", 0))
        XCTAssertEqual(w.end.timeIntervalSince(w.start), 86_400)
        let t = ReplayDays.window(day: "2026-11-26", now: now, timeZone: la)!
        XCTAssertTrue(t.isToday)
        XCTAssertEqual(t.end, now.addingTimeInterval(60))     // today ends just after now
        // 2026-11-01: clocks go back, a 25-hour day; 2026-03-08: forward, 23 hours.
        let fall = ReplayDays.window(day: "2026-11-01", now: now, timeZone: la)!
        XCTAssertEqual(fall.end.timeIntervalSince(fall.start), 25 * 3600)
        let spring = ReplayDays.window(day: "2026-03-08", now: now, timeZone: la)!
        XCTAssertEqual(spring.end.timeIntervalSince(spring.start), 23 * 3600)
        XCTAssertNil(ReplayDays.window(day: "bad", now: now, timeZone: la))
    }

    func testDayCacheDropsLeastRecentlyUsed() {
        var c = DayCache<Int>(capacity: 2)
        c.put("a", 1); c.put("b", 2)
        XCTAssertEqual(c.get("a"), 1)          // a is now the most recent
        c.put("c", 3)                          // drops b
        XCTAssertNil(c.get("b"))
        XCTAssertEqual(c.get("a"), 1)
        XCTAssertEqual(c.get("c"), 3)
        c.put("a", 9)
        XCTAssertEqual(c.get("a"), 9)
        XCTAssertEqual(c.days.count, 2)
    }
}

final class TimelineScaleTests: XCTestCase {
    let start = Date(timeIntervalSince1970: 1_800_000_000)

    func testMapsInsideTheTrackOnly() {
        let s = TimelineScale(start: start, span: 86_400, width: 800)
        XCTAssertEqual(s.x(start), 0)
        XCTAssertEqual(s.x(start.addingTimeInterval(43_200)), 400, accuracy: 1e-9)
        XCTAssertEqual(s.x(s.end), 800)
        // A time of another day stays on the track's edge (never over the controls on the left).
        XCTAssertEqual(s.x(start.addingTimeInterval(-5 * 3600)), 0)
        XCTAssertEqual(s.x(start.addingTimeInterval(30 * 3600)), 800)
        XCTAssertFalse(s.contains(start.addingTimeInterval(-60)))
        XCTAssertTrue(s.contains(start.addingTimeInterval(19 * 3600)))
    }

    func testTimeIsTheInverseAndClamped() {
        let s = TimelineScale(start: start, span: 25 * 3600, width: 1000) // a 25-hour day
        for x in [0.0, 123.4, 500, 999.9, 1000] { XCTAssertEqual(s.x(s.time(x)), x, accuracy: 1e-6) }
        XCTAssertEqual(s.time(-50), start)
        XCTAssertEqual(s.time(5000), s.end)
        XCTAssertEqual(TimelineScale(start: start, span: 86_400, width: 0).x(start.addingTimeInterval(3600)), 0)
    }
}
