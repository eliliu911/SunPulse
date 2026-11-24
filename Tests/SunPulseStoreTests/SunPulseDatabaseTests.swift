import XCTest
@testable import SunPulseKit
@testable import SunPulseStore

final class SunPulseDatabaseTests: XCTestCase {
    let la = TimeZone(identifier: "America/Los_Angeles")!
    let t0 = Date(timeIntervalSince1970: 1_795_392_000) // 2026-11-23 00:00 UTC = 2026-11-22 16:00 PST

    func counters(_ dt: TimeInterval, pv: Double, imp: Double, exp: Double) -> EnergyCounters {
        EnergyCounters(time: t0.addingTimeInterval(dt), pvKWh: pv, importedKWh: imp, exportedKWh: exp)
    }

    func testLiveInsertAndLatest() throws {
        let db = try SunPulseDatabase.inMemory(timeZone: la)
        let p = SitePower(time: t0, pvKW: 0, gridKW: 1.362, loadKW: 1.362, pvSource: .livedata, gridSource: .meter)
        try db.insertLive(p, live: nil, counters: counters(0, pv: 12345.6, imp: 10000, exp: 11000))
        let row = try XCTUnwrap(db.latestLive())
        XCTAssertEqual(row.ts, 1_795_392_000)
        XCTAssertEqual(row.gridKW, 1.362)
        XCTAssertEqual(row.gridSource, "meter")
        XCTAssertEqual(row.pvLifetimeKWh, 12345.6)
        XCTAssertEqual(try db.lastCounters()?.importedKWh, 10000)
    }

    func testEnergyAccumulatesIntoSlotsAndLocalDays() throws {
        let db = try SunPulseDatabase.inMemory(timeZone: la)
        let s = [counters(0, pv: 10, imp: 100, exp: 50),
                 counters(600, pv: 10.5, imp: 100.2, exp: 50.4),
                 counters(1200, pv: 11, imp: 100.3, exp: 50.9),
                 counters(1500, pv: 0.25, imp: 100.4, exp: 51.0),        // PV counter reset
                 counters(8 * 3600 + 60, pv: 1.25, imp: 101.4, exp: 51.0)] // 8 h gap into the next local day
        for (a, b) in zip(s, s.dropFirst()) { try db.addEnergy(from: a, to: b) }

        let slots = try db.energySlots(from: t0, to: t0.addingTimeInterval(3600))
        XCTAssertEqual(slots.map(\.slot), [1_795_392_000, 1_795_392_900])
        XCTAssertEqual(slots[0].totals.pvKWh, 0.5, accuracy: 1e-9)
        XCTAssertEqual(slots[1].totals.pvKWh, 0.75, accuracy: 1e-9)

        let days = try db.energy(.day)
        // The gap's energy (crossing midnight) is in energy_gap only, never in one slot or day.
        XCTAssertEqual(days.map(\.period), ["2026-11-22"])
        let gaps = try db.energyGaps(from: t0, to: t0.addingTimeInterval(86_400))
        XCTAssertEqual(gaps.count, 1)
        XCTAssertEqual(gaps[0].pvKWh, 1.0, accuracy: 1e-9)
        XCTAssertEqual(days[0].pvKWh, 1.25, accuracy: 1e-9)
        XCTAssertEqual(days[0].importedKWh, 0.4, accuracy: 1e-9)
        XCTAssertEqual(days[0].exportedKWh, 1.0, accuracy: 1e-9)
        XCTAssertEqual(days[0].loadKWh, 0.65, accuracy: 1e-9)

        let months = try db.energy(.month)
        XCTAssertEqual(months.map(\.period), ["2026-11"])
        XCTAssertEqual(months[0].pvKWh, 1.25, accuracy: 1e-9)
        XCTAssertEqual(try db.energy(.year).first?.period, "2026")
        XCTAssertEqual(try db.energy(.day, from: "2026-11-23").map(\.period), [])
    }

    /// A gap inside one local day counts for the day but never lands in the slot after it.
    func testGapWithinDayGoesToDayNotSlot() throws {
        let db = try SunPulseDatabase.inMemory(timeZone: la)
        let a = counters(-6 * 3600, pv: 10, imp: 100, exp: 50)          // 10:00 PST
        let b = counters(-4 * 3600, pv: 12, imp: 100.5, exp: 50)        // 12:00 PST, after a 2 h gap
        let c = counters(-4 * 3600 + 600, pv: 12.1, imp: 100.5, exp: 50)
        try db.addEnergy(from: a, to: b); try db.addEnergy(from: b, to: c)
        let slots = try db.energySlots(from: t0.addingTimeInterval(-7 * 3600), to: t0)
        XCTAssertEqual(slots.reduce(0) { $0 + $1.totals.pvKWh }, 0.1, accuracy: 1e-9) // only the real slot
        let day = try XCTUnwrap(db.energy(.day).first)
        XCTAssertEqual(day.pvKWh, 2.1, accuracy: 1e-9)
        XCTAssertEqual(try db.energyGaps(from: t0.addingTimeInterval(-86_400), to: t0).first?.pvKWh ?? 0, 2.0, accuracy: 1e-9)
    }

    func testMetersLatestPerSerial() throws {
        let db = try SunPulseDatabase.inMemory()
        let vars: [String: Any] = [
            "/sys/devices/meter/0/sn": "PVS6M00000001c", "/sys/devices/meter/0/prodMdlNm": "PVS6M0400c",
            "/sys/devices/meter/0/p3phsumKw": "1.362024", "/sys/devices/meter/0/msmtEps": "2026-11-22T23:20:00Z",
            "/sys/devices/meter/1/sn": "PVS6M00000001p", "/sys/devices/meter/1/prodMdlNm": "PVS6M0400p",
            "/sys/devices/meter/1/p3phsumKw": "0.002413",
        ]
        let meters = VarserverParser.meters(from: vars)
        try db.insertMeters(meters, at: t0)
        var later = meters
        later[0].totalKW = 2.0
        try db.insertMeters(later, at: t0.addingTimeInterval(60))
        let latest = try db.latestMeters()
        XCTAssertEqual(latest.count, 2)
        XCTAssertEqual(latest.first { $0.kind == "consumption" }?.totalKW, 2.0)
        XCTAssertEqual(try db.count("meter_sample"), 4)
        XCTAssertEqual(try db.count("device"), 2)
    }

    func testInverterSampleOnlyWhenReportChanges() throws {
        let db = try SunPulseDatabase.inMemory()
        var inv = InverterReading(serial: "E00122000001", model: "AC_Module_Type_H", measuredAt: t0, acKW: 0.25,
                                  acVolts: 240, acAmps: nil, frequencyHz: 60, heatsinkC: 30, lifetimeKWh: 100,
                                  dcVolts: nil, dcAmps: nil, dcKW: nil)
        XCTAssertEqual(try db.insertInverters([inv], at: t0), 1)
        XCTAssertEqual(try db.insertInverters([inv], at: t0.addingTimeInterval(60)), 0) // same msmtEps
        inv.measuredAt = t0.addingTimeInterval(300)
        inv.acKW = 0.3
        XCTAssertEqual(try db.insertInverters([inv], at: t0.addingTimeInterval(360)), 1)
        XCTAssertEqual(try db.latestInverters().first?.acKW, 0.3)
        XCTAssertEqual(try db.latestInverters().first?.model, "AC_Module_Type_H")
    }

    func testPanelDailyEnergyFromLifetimeDifferences() throws {
        let la = TimeZone(identifier: "America/Los_Angeles")!
        let db = try SunPulseDatabase.inMemory(timeZone: la)
        let day1 = Date(timeIntervalSince1970: 1_795_370_400) // 2026-11-22 08:00 PST
        func report(_ t: Date, _ kwh: Double) throws {
            let inv = InverterReading(serial: "E00122000001", model: "AC_Module_Type_H", measuredAt: t, acKW: 0.2,
                                      acVolts: 240, acAmps: nil, frequencyHz: 60, heatsinkC: 30, lifetimeKWh: kwh,
                                      dcVolts: 38, dcAmps: 5, dcKW: nil)
            try db.insertInverters([inv], at: t)
        }
        try report(day1, 500.0)
        try report(day1.addingTimeInterval(3600), 500.3)
        try report(day1.addingTimeInterval(7200), 500.75)
        let day2 = day1.addingTimeInterval(86_400)
        try report(day2, 500.8)                                 // overnight change counts for day 2
        try report(day2.addingTimeInterval(3600), 501.0)
        let rows = try db.panelDaily(serial: "E00122000001", from: "2026-11-01", to: "2026-11-30")
        XCTAssertEqual(rows.map(\.day), ["2026-11-22", "2026-11-23"])
        XCTAssertEqual(rows[0].kWh, 0.75, accuracy: 1e-9)
        XCTAssertEqual(rows[1].kWh, 0.25, accuracy: 1e-9)

        // Inventory keeps the last reading; today's energy comes from the daily table.
        let inv = try XCTUnwrap(db.latestInverters(now: day2.addingTimeInterval(5 * 3600)).first)
        XCTAssertEqual(inv.lifetimeKWh, 501.0)
        XCTAssertEqual(inv.dcVolts, 38)
        XCTAssertEqual(try XCTUnwrap(inv.todayKWh), 0.25, accuracy: 1e-9)
        XCTAssertEqual(inv.ts, Int64(day2.addingTimeInterval(3600).timeIntervalSince1970))
        // Still listed a day later with no reports (0 kWh today), even after raw samples expire.
        try db.applyRetention(now: day2.addingTimeInterval(10 * 86_400))
        let later = try XCTUnwrap(db.latestInverters(now: day2.addingTimeInterval(10 * 86_400)).first)
        XCTAssertEqual(later.todayKWh, 0)
        XCTAssertEqual(later.lifetimeKWh, 501.0)
    }

    func testAlertsDedupeAndResolve() throws {
        let db = try SunPulseDatabase.inMemory()
        let a = AlertEvent(code: .gatewayOffline, level: .critical, params: ["minutes": "6"], raisedAt: t0)
        XCTAssertTrue(try db.raiseAlert(a))
        XCTAssertFalse(try db.raiseAlert(a))
        XCTAssertEqual(try db.alerts(openOnly: true).first?.params, ["minutes": "6"])
        try db.resolveAlerts(code: .gatewayOffline, at: t0.addingTimeInterval(60))
        XCTAssertTrue(try db.alerts(openOnly: true).isEmpty)
        XCTAssertEqual(try db.alerts().first?.resolvedAt, 1_795_392_060)
        XCTAssertTrue(try db.raiseAlert(a)) // can open again after resolving
    }

    func testRetention() throws {
        let db = try SunPulseDatabase.inMemory()
        let p = SitePower(time: t0, pvKW: 1, gridKW: nil, loadKW: nil, pvSource: .meter, gridSource: nil)
        let empty = EnergyCounters(time: t0, pvKWh: nil, importedKWh: nil, exportedKWh: nil)
        for days in [0.0, 8, 31] {
            var q = p; q.time = t0.addingTimeInterval(-days * 86_400)
            try db.insertLive(q, live: nil, counters: empty)
            try db.insertGateway(GatewayInfo(serial: nil, model: "PVS6", softwareVersion: nil, hardwareVersion: nil,
                                             uptimeSeconds: nil, cpuPercent: nil, ramPercent: nil, flashPercent: nil,
                                             flashWearPercent: nil), at: q.time)
        }
        try db.addEnergy(from: counters(-40 * 86_400, pv: 1, imp: 1, exp: 1),
                         to: counters(-40 * 86_400 + 60, pv: 2, imp: 1, exp: 1))
        try db.applyRetention(now: t0)
        XCTAssertEqual(try db.count("live_sample"), 2)    // 0 and 8 days old
        XCTAssertEqual(try db.count("gateway_sample"), 1) // only today
        XCTAssertEqual(try db.count("energy_daily"), 1)   // energy is kept
    }

    func testPowerHistoryBuckets() throws {
        let db = try SunPulseDatabase.inMemory()
        let empty = EnergyCounters(time: t0, pvKWh: nil, importedKWh: nil, exportedKWh: nil)
        for (i, pv) in [1.0, 3.0, 5.0].enumerated() {
            let p = SitePower(time: t0.addingTimeInterval(Double(i) * 100), pvKW: pv, gridKW: -pv, loadKW: 0,
                              pvSource: .livedata, gridSource: .livedata)
            try db.insertLive(p, live: nil, counters: empty)
        }
        let pts = try db.powerHistory(from: t0, to: t0.addingTimeInterval(600), step: 150)
        XCTAssertEqual(pts.map(\.ts), [1_795_392_000, 1_795_392_150])
        XCTAssertEqual(pts[0].pvKW, 2.0)
        XCTAssertEqual(pts[0].samples, 2)
        XCTAssertEqual(pts[1].gridKW, -5.0)
    }

    func testCheckpointTruncatesWAL() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("sp-ckpt-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appendingPathComponent("t.sqlite").path
        let db = try SunPulseDatabase(path: path)
        try db.applyRetention()
        try db.checkpoint()
        let wal = try FileManager.default.attributesOfItem(atPath: path + "-wal")[.size] as? NSNumber
        XCTAssertEqual(wal?.intValue ?? 0, 0)
    }
}
