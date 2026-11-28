import XCTest
@testable import SunPulseClient

final class PanelOverlayTests: XCTestCase {
    let tz = TimeZone(identifier: "America/Los_Angeles")!

    /// Local midnight of 2026-11-25 in Los Angeles (UTC−8).
    let day1: Int64 = 1_795_593_600

    func slot(_ base: Int64, _ hour: Double) -> Int64 { base + Int64(hour * 3600) }

    func testWattsCurvesPerDayWithGapsAndClockHours() {
        let day2 = day1 + 86_400
        var s: [APIInverterSlot] = []
        for h in [10.0, 10.25, 10.5, 11.0] { s.append(.init(slot: slot(day1, h), serial: "A", kwAvg: 0.2, kWh: 0.05)) }
        s.append(.init(slot: slot(day2, 12), serial: "A", kwAvg: 0.3, kWh: 0.07))
        let r = PanelOverlay.build(slots: s, serial: "A", peers: [], mode: .watts, timeZone: tz)
        XCTAssertEqual(r.points.map(\.day), ["2026-11-25", "2026-11-25", "2026-11-25", "2026-11-25", "2026-11-26"])
        XCTAssertEqual(r.points.first?.hour ?? 0, 10.125, accuracy: 1e-9) // slot middle
        XCTAssertEqual(r.points.first?.value ?? 0, 200, accuracy: 1e-9)
        // 10:45 is missing → 11:00 starts a new segment; the next day another one.
        XCTAssertEqual(r.points.map(\.segment), [1, 1, 1, 2, 3])
        XCTAssertEqual(r.days.map(\.day), ["2026-11-25", "2026-11-26"])
        XCTAssertEqual(r.days[0].kWh ?? 0, 0.2, accuracy: 1e-9)
        XCTAssertNil(r.days[0].peerKWh)
    }

    func testRatioToPeerMedianExcludesSelfAndNeedsPeers() {
        let t = slot(day1, 12), t2 = slot(day1, 12.25)
        let s: [APIInverterSlot] = [
            .init(slot: t, serial: "A", kwAvg: 0.1, kWh: 0.025),
            .init(slot: t, serial: "B", kwAvg: 0.2, kWh: 0.05),
            .init(slot: t, serial: "C", kwAvg: 0.2, kWh: 0.05),
            .init(slot: t, serial: "X", kwAvg: 5, kWh: 1), // not a peer: ignored
            .init(slot: t2, serial: "A", kwAvg: 0.1),
            .init(slot: t2, serial: "B", kwAvg: 0.2), // one peer only: no ratio
        ]
        let r = PanelOverlay.build(slots: s, serial: "A", peers: ["A", "B", "C"], mode: .ratio, timeZone: tz)
        XCTAssertEqual(r.points.count, 1)
        XCTAssertEqual(r.points[0].value, 0.5, accuracy: 1e-9)
        XCTAssertEqual(r.days[0].peerKWh ?? 0, 0.05, accuracy: 1e-9)
        XCTAssertEqual(r.days[0].relative ?? 0, -0.5, accuracy: 1e-9)
    }

    func testRatioSkipsDarkSlots() {
        let t = slot(day1, 7)
        let s: [APIInverterSlot] = [.init(slot: t, serial: "A", kwAvg: 0.005),
                                    .init(slot: t, serial: "B", kwAvg: 0.01), .init(slot: t, serial: "C", kwAvg: 0.01)]
        XCTAssertTrue(PanelOverlay.build(slots: s, serial: "A", peers: ["B", "C"], mode: .ratio, timeZone: tz).points.isEmpty)
    }

    func testRatioSkipsDuskSlotsAgainstTheDayPeak() {
        let noon = slot(day1, 12), dusk = slot(day1, 16)
        let s: [APIInverterSlot] = [
            .init(slot: noon, serial: "A", kwAvg: 0.2), .init(slot: noon, serial: "B", kwAvg: 0.2), .init(slot: noon, serial: "C", kwAvg: 0.2),
            // 25 W against 2.5 W peers: above the absolute floor, but only 12.5 % of noon (cut-off 25 %).
            .init(slot: dusk, serial: "A", kwAvg: 0.075), .init(slot: dusk, serial: "B", kwAvg: 0.025), .init(slot: dusk, serial: "C", kwAvg: 0.025),
        ]
        let r = PanelOverlay.build(slots: s, serial: "A", peers: ["B", "C"], mode: .ratio, timeZone: tz)
        XCTAssertEqual(r.points.map(\.value), [1])
    }

    func testRelativeRoundsToWholePercent() {
        let d = PanelOverlay.DayStats(day: "x", kWh: 0.809, peerKWh: 0.81)
        XCTAssertEqual(d.relative, 0)
        XCTAssertEqual(d.relative?.sign, .plus)
    }

    func testDSTDayKeepsWallClockHours() {
        // 2026-11-01: clocks go back at 02:00 in Los Angeles; 12:00 local is 13 h after midnight.
        let midnight: Int64 = 1_793_516_400 // 2026-11-01 00:00 PDT
        let r = PanelOverlay.build(slots: [.init(slot: midnight + 13 * 3600, serial: "A", kwAvg: 0.2)],
                                   serial: "A", peers: [], mode: .watts, timeZone: tz)
        XCTAssertEqual(r.points.first?.day, "2026-11-01")
        XCTAssertEqual(r.points.first?.hour ?? 0, 12.125, accuracy: 1e-9)
    }

    func testSlotJSONMatchesDaemon() throws {
        let json = #"[{"slot":1795593600,"serial":"A","kwAvg":0.2,"kwMax":0.25,"kWh":null,"heatsinkAvg":30.5,"samples":3}]"#
        let rows = try JSONDecoder().decode([APIInverterSlot].self, from: Data(json.utf8))
        XCTAssertEqual(rows.first?.heatsinkAvg, 30.5)
        XCTAssertNil(rows.first?.kWh)
    }
}
