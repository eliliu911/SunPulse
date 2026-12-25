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

    /// In the replay the flows match the grid and home figures beside them, also under moving clouds,
    /// when the PV of the moment differs from the PV read with the meters.
    func testReplayFlowsMatchTheReadings() throws {
        let base = Int64(dayStart.timeIntervalSince1970)
        var p = APIPowerPoint(ts: base + 50_400, pvKW: 3.33, gridKW: -1.19, loadKW: 1.48, samples: 15)
        func live() throws -> APILive {
            try XCTUnwrap(Replay.snapshot(at: dayStart.addingTimeInterval(50_500), points: [p], slots: [], live: nil, day: "2026-11-22", calendar: cal).live)
        }
        XCTAssertEqual(try live().flows.solarToGrid, 1.85, accuracy: 1e-9) // an older sunpulsed
        p.snapshotPVKW = 2.67; p.gridAgeS = 130
        let l = try live()
        XCTAssertEqual(l.pvKW, 3.33) // the PV card keeps the PV of the moment
        XCTAssertEqual(l.flows.solarToGrid, l.exportKW, accuracy: 1e-9)
        XCTAssertEqual(l.flows.solarToHome, 1.48, accuracy: 1e-9)
        XCTAssertEqual(l.flows.gridToHome, 0, accuracy: 1e-9)
        XCTAssertEqual(l.gridAgeS, 130)
    }

    func testReplaySnapshot() throws {
        let base = Int64(dayStart.timeIntervalSince1970)
        let pts = [APIPowerPoint(ts: base + 36_000, pvKW: 1, gridKW: 0.5, loadKW: 1.5, samples: 1),
                   APIPowerPoint(ts: base + 43_200, pvKW: 4, gridKW: -2, loadKW: 2, samples: 1),
                   APIPowerPoint(ts: base + 50_400, pvKW: 2, gridKW: 0, loadKW: 2, samples: 1)]
        // 10:00–11:00: 0.25 kWh PV and 0.125 kWh import per quarter; 12:00–13:00: 1 kWh PV, 0.5 kWh export.
        let slots = (0..<4).map { APIEnergySlot(slot: base + 36_000 + $0 * 900, pvKWh: 0.25, importedKWh: 0.125, exportedKWh: 0, loadKWh: 0.375) }
            + (0..<4).map { APIEnergySlot(slot: base + 43_200 + $0 * 900, pvKWh: 1, importedKWh: 0, exportedKWh: 0.5, loadKWh: 0.5) }
        let end = dayStart.addingTimeInterval(60_000)
        func at(_ s: TimeInterval, now: Date? = nil, gaps: [APIEnergyGap] = []) -> DaySnapshot {
            Replay.snapshot(at: dayStart.addingTimeInterval(s), points: pts, slots: slots, gaps: gaps, live: nil, day: "2026-11-22",
                            now: now ?? end, calendar: cal)
        }
        let s = at(40_000)
        XCTAssertEqual(s.live?.pvKW, 1)
        XCTAssertEqual(s.hours.count, 1)
        XCTAssertEqual(s.totals.pvKWh, 1, accuracy: 1e-9)
        XCTAssertEqual(s.totals.loadKWh, 1.5, accuracy: 1e-9)
        XCTAssertEqual(s.peakPV?.kW, 1)

        // Only the energy up to the moment: 10:05 is a third of the first quarter, not the whole hour.
        XCTAssertEqual(at(36_300).totals.pvKWh, 0.25 / 3, accuracy: 1e-9)
        XCTAssertEqual(at(36_300).hours.first?.pvKWh ?? 0, 0.25 / 3, accuracy: 1e-9)
        XCTAssertEqual(at(36_000).totals.pvKWh, 0)
        XCTAssertTrue(at(36_000).hours.isEmpty)
        XCTAssertEqual(at(45_000).totals.pvKWh, 3, accuracy: 1e-9)
        XCTAssertEqual(at(45_000).totals.exportedKWh, 1, accuracy: 1e-9)
        XCTAssertEqual(at(45_000).peakPV?.kW, 4)
        // The slot of now holds energy only up to now: five minutes into it, 12:04 is 4/5 of it.
        XCTAssertEqual(at(43_440, now: dayStart.addingTimeInterval(43_500)).totals.pvKWh, 1 + 0.8, accuracy: 1e-9)
        XCTAssertEqual(at(43_500, now: dayStart.addingTimeInterval(43_500)).totals.pvKWh, 2, accuracy: 1e-9)

        // An outage counts once it is over; one from yesterday never does.
        let gaps = [APIEnergyGap(from: base - 3600, to: base + 600, pvKWh: 9, importedKWh: 9, exportedKWh: 9),
                    APIEnergyGap(from: base + 39_600, to: base + 43_000, pvKWh: 2, importedKWh: 0.5, exportedKWh: 1)]
        XCTAssertEqual(at(42_000, gaps: gaps).totals.pvKWh, 1, accuracy: 1e-9)
        XCTAssertEqual(at(43_100, gaps: gaps).totals.pvKWh, 3, accuracy: 1e-9)
        XCTAssertEqual(at(43_100, gaps: gaps).totals.importedKWh, 1, accuracy: 1e-9)
        XCTAssertEqual(at(43_100, gaps: gaps).totals.exportedKWh, 1, accuracy: 1e-9)

        // Without slots (older sunpulsed) the energy comes from the curve up to the moment.
        let old = Replay.snapshot(at: dayStart.addingTimeInterval(45_000), points: pts, slots: nil, live: nil, day: "2026-11-22",
                                  now: end, calendar: cal)
        XCTAssertEqual(old.totals.pvKWh, 5.0 / 12, accuracy: 1e-9)
        let w = try XCTUnwrap(Replay.solarWindow(pts))
        XCTAssertEqual(w.rise, pts[0].date)
        XCTAssertEqual(w.set, pts[2].date)
    }

    /// Replay shares: what each panel had made by the moment, not its share of now.
    func testPanelEnergyAtAMoment() {
        let base = Int64(dayStart.timeIntervalSince1970)
        func slot(_ sn: String, _ s: Int64, _ kWh: Double?) -> APIInverterSlot {
            APIInverterSlot(slot: base + s, serial: sn, kwAvg: 0, kwMax: 0, kWh: kWh, heatsinkAvg: nil, heatsinkMax: nil, samples: 3)
        }
        // "east" works in the morning, "west" in the afternoon; "gap" was silent 10:15–11:45.
        let slots = ["east": [slot("east", 36_000, 0.2), slot("east", 36_900, 0.2), slot("east", 50_400, nil)],
                     "west": [slot("west", 36_000, 0), slot("west", 49_500, 0), slot("west", 50_400, 0.1)],
                     "gap": [slot("gap", 36_000, 0.1), slot("gap", 42_300, 0.7)]]
        let counters = ["east": 0.4, "west": 0.5, "gap": 0.8, "new": 0.6]
        let now = dayStart.addingTimeInterval(54_000) // 15:00; the slots end at 14:15 (gap: 12:00)
        func at(_ s: TimeInterval) -> [String: Double] {
            Replay.panelEnergy(at: dayStart.addingTimeInterval(s), slots: slots, counters: counters, now: now, calendar: cal)
        }
        XCTAssertEqual(at(36_450)["east"] ?? 0, 0.1, accuracy: 1e-9) // half of the first slot
        XCTAssertEqual(at(37_800)["east"] ?? 0, 0.4, accuracy: 1e-9)
        XCTAssertEqual(at(37_800)["west"] ?? 0, 0, accuracy: 1e-9)
        // The silence's energy lies in the silence: half of it at its middle.
        XCTAssertEqual(at(40_050)["gap"] ?? 0, 0.1 + 0.35, accuracy: 1e-9)
        // Not in a slot yet: between the last slot and now; at now it is the counter, as in live mode.
        XCTAssertEqual(at(52_650)["west"] ?? 0, 0.1 + 0.2, accuracy: 1e-9)
        for (sn, kWh) in counters { XCTAssertEqual(at(54_000)[sn] ?? 0, kWh, accuracy: 1e-9) }
        // No slots at all (older sunpulsed): in proportion to the counters, as before.
        let old = Replay.panelEnergy(at: dayStart.addingTimeInterval(27_000), slots: [:], counters: counters, now: now, calendar: cal)
        for (sn, kWh) in counters { XCTAssertEqual(old[sn] ?? 0, kWh / 2, accuracy: 1e-9) }
        XCTAssertNil(at(40_000)["gone"])
    }

    /// "vs. yesterday" on the overview: the same time of day on both sides, live and in the replay.
    func testYesterdayAtTheSameTime() {
        let d = Int64(dayStart.timeIntervalSince1970), y = d - 86_400
        // Both days make 0.4 kWh per quarter from 08:00 (yesterday until 16:00, today so far until 12:05).
        func quarters(_ base: Int64, _ to: Int64) -> [APIEnergySlot] {
            stride(from: Int64(28_800), to: to, by: 900).map { APIEnergySlot(slot: base + $0, pvKWh: 0.4 * Double(min(900, to - $0)) / 900, importedKWh: 0, exportedKWh: 0, loadKWh: 0) }
        }
        let slots = quarters(y, 57_600) + quarters(d, 43_500), until = dayStart.addingTimeInterval(43_500)
        func at(_ s: TimeInterval, _ gaps: [APIEnergyGap] = [], from: Int64? = nil, slots own: [APIEnergySlot]? = nil) -> (kWh: Double, change: Double?)? {
            Replay.yesterday(at: dayStart.addingTimeInterval(s), slots: own ?? slots, gaps: gaps,
                             recordedFrom: Date(timeIntervalSince1970: TimeInterval(from ?? y)), until: until, calendar: cal)
        }
        XCTAssertEqual(at(43_500)?.change ?? 1, 0, accuracy: 1e-9)   // five minutes into a slot: equal, not −2 %
        XCTAssertEqual(at(50_000)?.change ?? 1, 0, accuracy: 1e-9)   // gateway offline since 12:05: up to there
        XCTAssertEqual(at(36_300)?.change ?? 1, 0, accuracy: 1e-9)   // replay
        XCTAssertEqual(at(36_300)?.kWh ?? 0, 0.4 * 7500 / 900, accuracy: 1e-9)
        // Before sunrise there is a figure (0 kWh) but no change.
        XCTAssertEqual(at(18_000)?.kWh, 0)
        XCTAssertNil(at(18_000)?.change)
        // Yesterday's outage 08:00–11:00 counts with its energy once over, and hides the comparison while it ran.
        let rest = slots.filter { $0.slot < y + 28_800 || $0.slot >= y + 39_600 }
        let outage = [APIEnergyGap(from: y + 28_800, to: y + 39_600, pvKWh: 4.8, importedKWh: 0, exportedKWh: 0)]
        XCTAssertEqual(at(43_500, outage, slots: rest)?.change ?? 1, 0, accuracy: 1e-9)
        XCTAssertNil(at(36_300, outage, slots: rest))
        XCTAssertNil(at(43_500, from: y + 36_000))                   // installed yesterday at 10:00
    }

    /// The heatmap in the replay: figures and states of the moment, by the live rules.
    func testPanelSummaryAtAMoment() {
        let base = Int64(dayStart.timeIntervalSince1970)
        let serials = ["a", "b", "c", "d", "e"]
        // Site power: dark until 07:00, then 2 kW; 5-minute points up to 17:00, dark again from 16:30.
        let power = stride(from: Int64(0), through: 61_200, by: 300).map { t in
            APIPowerPoint(ts: base + t, pvKW: t < 25_200 || t >= 59_400 ? 0 : 2, gridKW: 0, loadKW: 1, samples: 1)
        }
        func curve(_ kW: Double, _ range: ClosedRange<Int64>) -> [APIInverterPoint] {
            stride(from: range.lowerBound, through: range.upperBound, by: 300).map { APIInverterPoint(ts: base + $0, kW: kW, heatsinkC: 30) }
        }
        var curves = Dictionary(uniqueKeysWithValues: serials.map { ($0, curve(0.25, 25_200...59_100)) })
        curves["b"] = curve(0.1, 25_200...59_100)                                  // 40 % of the others: low
        curves["c"] = curve(0.25, 25_200...39_600) + curve(0.25, 50_400...59_100)  // silent 11:00–14:00
        // Now (evening) every panel sleeps, with other figures than at the moment.
        let now = serials.map { sn -> APIInverter in
            var i = inverter(sn, 0, ts: base + 59_100); i.status = "sleeping"; i.todayKWh = 9; i.dcVolts = 40; i.roof = "7"; return i
        }
        func at(_ s: TimeInterval, sun: Double, keys: [String: String] = [:]) -> PanelSummary {
            PanelSummary.replay(at: dayStart.addingTimeInterval(s), inverters: now, curves: curves, energy: ["a": 0.5, "b": 0.2],
                                power: power, sunElevation: sun, ratedKW: 5, keys: keys, lowPercent: 40, silentAfter: 1800)
        }
        let noon = at(43_200, sun: 35)
        XCTAssertFalse(noon.isSleeping)
        XCTAssertEqual(noon.panels.map(\.status), [.producing, .low, .offline, .producing, .producing])
        XCTAssertEqual(noon.panels.map(\.label), ["P01", "P02", "P03", "P04", "P05"])
        XCTAssertEqual(noon.panels[0].inverter.acKW, 0.25, accuracy: 1e-9)
        XCTAssertEqual(noon.panels[0].inverter.todayKWh, 0.5)
        XCTAssertEqual(noon.panels[0].groupID, 7)
        XCTAssertNil(noon.panels[0].inverter.dcVolts)
        XCTAssertEqual(noon.panels[2].inverter.acKW, 0)
        XCTAssertEqual(noon.online, 4)
        // Ten minutes into the silence it still counts as reporting, as live.
        XCTAssertEqual(at(40_200, sun: 35).panels[2].status, .producing)
        // Low is judged only against enough panels of the same facing, and only under a high sun.
        XCTAssertEqual(at(43_200, sun: 35, keys: ["a": "f0", "b": "f1", "d": "f0", "e": "f0"]).panels[1].status, .producing)
        XCTAssertEqual(at(43_200, sun: 10).panels[1].status, .producing)
        // Night before and after: sleeping, coloured by the energy so far.
        XCTAssertTrue(at(10_800, sun: -40).isSleeping)
        XCTAssertEqual(at(10_800, sun: -40).panels.map(\.status), Array(repeating: .sleeping, count: 5))
        XCTAssertTrue(at(61_200, sun: -5).isSleeping)
        XCTAssertEqual(at(61_200, sun: -5).maxTodayKWh, 0.5)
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
