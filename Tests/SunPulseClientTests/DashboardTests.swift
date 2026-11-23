import XCTest
@testable import SunPulseClient

final class DashboardTests: XCTestCase {
    let la = TimeZone(identifier: "America/Los_Angeles")!
    var cal: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = la; return c }
    /// 2026-11-22 00:00 PST
    let dayStart = Date(timeIntervalSince1970: 1_795_334_400)

    func testGaugeFraction() {
        XCTAssertEqual(GaugeMath.fraction(3, of: 6), 0.5)
        XCTAssertEqual(GaugeMath.fraction(9, of: 6), 1)
        XCTAssertEqual(GaugeMath.fraction(-1, of: 6), 0)
        XCTAssertEqual(GaugeMath.fraction(nil, of: 6), 0)
        XCTAssertEqual(GaugeMath.fraction(.nan, of: 6), 0)
        XCTAssertEqual(GaugeMath.fraction(1, of: 0), 0)
    }

    func testCenteredSpan() {
        XCTAssertEqual(GaugeMath.centeredSpan(10, range: 20).start, 0.5)
        XCTAssertEqual(GaugeMath.centeredSpan(10, range: 20).end, 0.75)
        XCTAssertEqual(GaugeMath.centeredSpan(-20, range: 20).start, 0)
        XCTAssertEqual(GaugeMath.centeredSpan(-20, range: 20).end, 0.5)
        XCTAssertEqual(GaugeMath.centeredSpan(99, range: 20).end, 1)
        XCTAssertEqual(GaugeMath.centeredSpan(0, range: 20).start, GaugeMath.centeredSpan(0, range: 20).end)
    }

    func testNetSign() {
        XCTAssertEqual(NetDirection(1.2), .importing)
        XCTAssertEqual(NetDirection(-0.8), .exporting)
        XCTAssertEqual(NetDirection(0.001), .balanced)
        let live = APILive(ts: 0, pvKW: 3, gridKW: -1, loadKW: 2)
        XCTAssertEqual(live.exportKW, 1)
        XCTAssertEqual(live.importKW, 0)
        XCTAssertEqual(live.solarToHomeKW, 2)
    }

    /// The energy-flow branches always add up, even when meters disagree (e.g. the 22:03 demo frame:
    /// pv 3.96, load 1.80, net −1.20 showed solar→home 2.76 > load).
    func testFlowConservation() {
        let cases: [APILive] = [
            APILive(ts: 0, pvKW: 3.96, gridKW: -1.2, loadKW: 1.8),
            APILive(ts: 0, pvKW: 0.01, gridKW: 0.9, loadKW: 0.91),
            APILive(ts: 0, pvKW: 0, gridKW: 1.4, loadKW: 1.4),
            APILive(ts: 0, pvKW: 2.5, gridKW: -0.5, loadKW: nil),
            APILive(ts: 0, pvKW: 1, gridKW: 1, loadKW: 2),
        ]
        for l in cases {
            let f = l.flows, pv = max(0, l.pvKW), load = l.loadKW ?? (pv + (l.gridKW ?? 0))
            XCTAssertEqual(f.solarToHome, min(pv, load), accuracy: 1e-9)
            XCTAssertEqual(f.solarToGrid, max(pv - load, 0), accuracy: 1e-9)
            XCTAssertEqual(f.gridToHome, max(load - pv, 0), accuracy: 1e-9)
            XCTAssertEqual(f.solarToHome + f.solarToGrid, pv, accuracy: 1e-9, "solar out = solar")
            XCTAssertEqual(f.solarToHome + f.gridToHome, load, accuracy: 1e-9, "home in = load")
            XCTAssertLessThanOrEqual(f.solarToHome, load + 1e-9)
        }
        XCTAssertEqual(APILive(ts: 0, pvKW: 3.96, gridKW: -1.2, loadKW: 1.8).flows.solarToHome, 1.8, accuracy: 1e-9)
        XCTAssertEqual(EnergyRatios.netGrid(APIEnergy(period: "d", pvKWh: 5, importedKWh: 1, exportedKWh: 3, loadKWh: 3)), -2)
    }

    func testHourlyAggregationFromSlots() {
        let t = Int64(dayStart.timeIntervalSince1970)
        let slots = [APIEnergySlot(slot: t + 36_000, pvKWh: 0.3, importedKWh: 0, exportedKWh: 0.1, loadKWh: 0.2),
                     APIEnergySlot(slot: t + 36_900, pvKWh: 0.4, importedKWh: 0, exportedKWh: 0.2, loadKWh: 0.2),
                     APIEnergySlot(slot: t + 39_600, pvKWh: 0.1, importedKWh: 0.3, exportedKWh: 0, loadKWh: 0.4)]
        let h = Hourly.fromSlots(slots, calendar: cal)
        XCTAssertEqual(h.count, 2)
        XCTAssertEqual(h[0].hour, dayStart.addingTimeInterval(36_000))
        XCTAssertEqual(h[0].pvKWh, 0.7, accuracy: 1e-9)
        XCTAssertEqual(h[0].exportedKWh, 0.3, accuracy: 1e-9)
        XCTAssertEqual(h[0].loadKWh, 0.4, accuracy: 1e-9)
        XCTAssertEqual(h[1].importedKWh, 0.3, accuracy: 1e-9)
        XCTAssertEqual(Hourly.cumulative(h) { $0.pvKWh }.last!, 0.8, accuracy: 1e-9)
    }

    func testHourlyEstimateFromPower() {
        let pts = (0..<12).map { i in
            APIPowerPoint(ts: Int64(dayStart.timeIntervalSince1970) + 43_200 + Int64(i * 300), pvKW: 2, gridKW: -1, loadKW: 1, samples: 30)
        }
        let h = Hourly.estimate(from: pts, step: 300, calendar: cal)
        XCTAssertEqual(h.count, 1)
        XCTAssertEqual(h[0].pvKWh, 2, accuracy: 1e-9)
        XCTAssertEqual(h[0].exportedKWh, 1, accuracy: 1e-9)
    }

    func testReplaySnapshot() throws {
        let base = Int64(dayStart.timeIntervalSince1970)
        let pts = [APIPowerPoint(ts: base + 36_000, pvKW: 1, gridKW: 0.5, loadKW: 1.5, samples: 1),
                   APIPowerPoint(ts: base + 43_200, pvKW: 4, gridKW: -2, loadKW: 2, samples: 1),
                   APIPowerPoint(ts: base + 50_400, pvKW: 2, gridKW: 0, loadKW: 2, samples: 1)]
        let hours = [HourEnergy(hour: dayStart.addingTimeInterval(36_000), pvKWh: 1, importedKWh: 0.5),
                     HourEnergy(hour: dayStart.addingTimeInterval(43_200), pvKWh: 4, exportedKWh: 2)]
        let s = Replay.snapshot(at: dayStart.addingTimeInterval(40_000), points: pts, hours: hours, live: nil, day: "2026-11-22")
        XCTAssertEqual(s.live?.pvKW, 1)
        XCTAssertEqual(s.hours.count, 1)
        XCTAssertEqual(s.totals.pvKWh, 1)
        XCTAssertEqual(s.totals.loadKWh, 1.5)
        XCTAssertEqual(s.peakPV?.kW, 1)
        let noon = Replay.snapshot(at: dayStart.addingTimeInterval(45_000), points: pts, hours: hours, live: nil, day: "2026-11-22")
        XCTAssertEqual(noon.peakPV?.kW, 4)
        XCTAssertEqual(noon.totals.exportedKWh, 2)
        let w = try XCTUnwrap(Replay.solarWindow(pts))
        XCTAssertEqual(w.rise, pts[0].date)
        XCTAssertEqual(w.set, pts[2].date)
    }

    func inverter(_ sn: String, _ kW: Double, ts: Int64) -> APIInverter {
        APIInverter(ts: ts, serial: sn, model: nil, measuredAt: ts, acKW: kW)
    }

    func testPanelSummary() throws {
        let now = Date(timeIntervalSince1970: 1_795_380_000)
        let t = Int64(now.timeIntervalSince1970)
        let invs = [inverter("E4", 0.10, ts: t), inverter("E1", 0.25, ts: t), inverter("E2", 0.26, ts: t - 3600),
                    inverter("E3", 0.24, ts: t)]
        let s = PanelSummary(inverters: invs, now: now, lowPercent: 40)
        XCTAssertEqual(s.panels.map(\.label), ["P01", "P02", "P03", "P04"])
        XCTAssertEqual(s.panels.map(\.status), [.producing, .offline, .producing, .low])
        XCTAssertEqual(try XCTUnwrap(s.medianKW), 0.24, accuracy: 1e-9) // fresh panels only
        XCTAssertEqual(s.online, 3)
        XCTAssertEqual(s.lowest?.label, "P04")
        XCTAssertEqual(s.attention.count, 2)
        // Groups come from device.roof (user-defined group ids); unassigned panels have none.
        XCTAssertEqual(s.panels.map(\.groupID), [nil, nil, nil, nil])
        var grouped = invs
        grouped[1].roof = "7"; grouped[3].roof = "9"
        XCTAssertEqual(PanelSummary(inverters: grouped, now: now).panels.map(\.groupID), [7, nil, 9, nil]) // sorted by serial: E1, E2, E3, E4

        let night = PanelSummary(inverters: invs.map { var i = $0; i.acKW = 0; return i }, now: now)
        XCTAssertTrue(night.isSleeping)
        XCTAssertTrue(night.panels.allSatisfy { $0.status == .sleeping && $0.relative == nil })
        XCTAssertNil(night.lowest)
    }

    func testPanelSummaryUsesDaemonStatusAtNight() {
        let now = Date(timeIntervalSince1970: 1_795_420_000)
        let lastReport = Int64(now.timeIntervalSince1970) - 4 * 3600
        let invs = (1...3).map { i -> APIInverter in
            var inv = inverter("E\(i)", 0, ts: lastReport)
            inv.status = "sleeping"; inv.todayKWh = Double(i); inv.dcVolts = 38
            return inv
        }
        let s = PanelSummary(inverters: invs, now: now)
        XCTAssertEqual(s.panels.count, 3) // the whole inventory, not an empty state
        XCTAssertTrue(s.isSleeping)
        XCTAssertEqual(s.online, 0)
        XCTAssertTrue(s.attention.isEmpty) // sleeping is not offline
        XCTAssertEqual(s.todayKWh, 6)
        XCTAssertEqual(s.maxTodayKWh, 3)
        XCTAssertEqual(s.panels[0].wattsLabelForTest, "—")
    }
}

extension PanelInfo {
    /// Mirrors the app's "—" for panels that are not reporting.
    var wattsLabelForTest: String { isReporting ? String(Int(inverter.acKW * 1000)) : "—" }
}
