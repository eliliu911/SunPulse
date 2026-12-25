import XCTest
import GRDB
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

    func testAlertLifecycleAckMuteHistoryAndRetention() throws {
        let db = try SunPulseDatabase.inMemory()
        let start = t0.addingTimeInterval(-960)
        let ids = try db.apply([.open(key: AlertKey("gateway.offline"), level: .critical, status: .active, params: ["minutes": "16"],
                                      startedAt: start, parentID: nil),
                                .open(key: AlertKey("panel.silent", "E1"), level: .warning, status: .active, params: [:],
                                      startedAt: t0, parentID: AlertEngine.newParent)], now: t0)
        XCTAssertEqual(ids.count, 2)
        var open = try db.openAlertStates()
        XCTAssertEqual(open.first { $0.key.code == "panel.silent" }?.parentID, ids[0]) // same-batch parent
        XCTAssertEqual(open.first { $0.key.code == "gateway.offline" }?.startedAt, start)

        XCTAssertTrue(try db.acknowledgeAlert(id: ids[0], at: t0.addingTimeInterval(60)))
        XCTAssertEqual(try db.alert(id: ids[0])?.status, "acknowledged")
        XCTAssertTrue(try db.muteAlert(id: ids[1], kind: .hour, until: t0.addingTimeInterval(3600), at: t0))
        XCTAssertEqual(try db.alert(id: ids[1])?.muteKind, "hour")
        XCTAssertTrue(try db.unmuteAlert(id: ids[1], at: t0))
        XCTAssertNil(try db.alert(id: ids[1])?.mutedUntil)

        try db.apply([.startClearing(id: ids[0], at: t0.addingTimeInterval(120))], now: t0.addingTimeInterval(120))
        try db.apply([.resolve(id: ids[0], at: t0.addingTimeInterval(120))], now: t0.addingTimeInterval(420))
        XCTAssertFalse(try db.acknowledgeAlert(id: ids[0], at: t0.addingTimeInterval(500))) // resolved: nothing to acknowledge
        let done = try XCTUnwrap(db.alert(id: ids[0]))
        XCTAssertEqual(done.status, "resolved")
        XCTAssertNil(done.clearingSince)
        XCTAssertEqual(done.resolvedAt, Int64(t0.timeIntervalSince1970) + 120)
        open = try db.openAlertStates()
        XCTAssertEqual(open.map(\.key.code), ["panel.silent"])

        // Filters: level, code, overlapping range, changed-since.
        let ts = Int64(t0.timeIntervalSince1970)
        XCTAssertEqual(try db.alerts(AlertFilter(level: "critical")).map(\.id), [ids[0]])
        XCTAssertEqual(try db.alerts(AlertFilter(code: "panel.silent")).map(\.id), [ids[1]])
        XCTAssertEqual(try db.alerts(AlertFilter(from: ts + 200, to: ts + 900)).map(\.id), [ids[1]]) // offline ended at +120
        XCTAssertEqual(Set(try db.alerts(AlertFilter(updatedSince: ts + 400)).map(\.id)), Set(ids))

        // Resolved alerts are kept for a year.
        try db.applyRetention(now: t0.addingTimeInterval(364 * 86_400))
        XCTAssertNotNil(try db.alert(id: ids[0]))
        try db.applyRetention(now: t0.addingTimeInterval(366 * 86_400))
        XCTAssertNil(try db.alert(id: ids[0]))
        XCTAssertNotNil(try db.alert(id: ids[1])) // still open: never deleted
        XCTAssertEqual(SunPulseDatabase.reboots([100, 400, 50, 300, 20, 30]), 2)
    }

    /// 0.11.7: the live sample and its energy are one transaction. If the energy write fails, the
    /// sample is not stored either, so the next poll starts again from the last stored counters.
    func testRecordLiveIsAtomic() throws {
        let db = try SunPulseDatabase.inMemory(timeZone: TimeZone(identifier: "America/Los_Angeles")!)
        let p = SitePower(time: t0, pvKW: 1, gridKW: nil, loadKW: nil, pvSource: .meter, gridSource: nil)
        let c0 = counters(0, pv: 100, imp: 10, exp: 5), c1 = counters(60, pv: 100.1, imp: 10, exp: 5)
        try db.recordLive(p, live: nil, counters: c0, previous: nil)
        var q = p; q.time = c1.time
        try db.writer.write { db in
            try db.execute(sql: "CREATE TRIGGER boom BEFORE INSERT ON energy_daily BEGIN SELECT RAISE(ABORT, 'boom'); END")
        }
        XCTAssertThrowsError(try db.recordLive(q, live: nil, counters: c1, previous: c0))
        XCTAssertEqual(try db.count("live_sample"), 1)
        XCTAssertEqual(try db.count("energy_15min"), 0)
        XCTAssertEqual(try db.lastCounters()?.pvKWh, 100)
        try db.writer.write { db in try db.execute(sql: "DROP TRIGGER boom") }
        try db.recordLive(q, live: nil, counters: c1, previous: c0)
        XCTAssertEqual(try db.count("live_sample"), 2)
        let pv = try db.writer.read { db in try Double.fetchOne(db, sql: "SELECT SUM(pv_kwh) FROM energy_daily") }
        XCTAssertEqual(try XCTUnwrap(pv), 0.1, accuracy: 1e-9)
    }

    func testSettingsSnapshotPairsRevisionAndValues() throws {
        let db = try SunPulseDatabase.inMemory()
        try db.setSettings(["a": "1"])
        try db.setSettings(["a": "2"])
        let snap = try db.settingsSnapshot()
        XCTAssertEqual(snap.revision, try db.settingsRevision())
        XCTAssertEqual(snap.values["a"], "2")
    }

    /// Peaks older than the 30 days of live samples come from the daily summaries.
    func testMaxPVUsesDaySummaries() throws {
        let db = try SunPulseDatabase.inMemory()
        let old = SitePower(time: t0.addingTimeInterval(-40 * 86_400), pvKW: 7.5, gridKW: nil, loadKW: nil, pvSource: .meter, gridSource: nil)
        let empty = EnergyCounters(time: old.time, pvKWh: nil, importedKWh: nil, exportedKWh: nil)
        try db.insertLive(old, live: nil, counters: empty)
        var now = old; now.time = t0; now.pvKW = 3
        try db.insertLive(now, live: nil, counters: empty)
        try db.summarizeFinishedDays(now: t0)
        try db.applyRetention(now: t0)
        XCTAssertEqual(try db.count("live_sample"), 1)
        XCTAssertEqual(try db.maxPVKW(since: t0.addingTimeInterval(-90 * 86_400)), 7.5)
    }

    /// 0.11.8: a database about to get a schema migration is copied first.
    func testBackupBeforeMigration() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("sp-mig-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appendingPathComponent("t.sqlite").path
        _ = try SunPulseDatabase(path: path) // fully migrated: no copy
        func backups() throws -> [String] { try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasSuffix(".bak") } }
        XCTAssertEqual(try backups(), [])
        let pool = try DatabasePool(path: path)
        let all = SunPulseDatabase.migrator(timeZone: .current).migrations
        try pool.write { try $0.execute(sql: "DELETE FROM grdb_migrations WHERE identifier = ?", arguments: [all.last!]) }
        try SunPulseDatabase.backupBeforeMigrating(pool, path: path, timeZone: .current)
        XCTAssertEqual(try backups(), ["t.sqlite.pre-\(all[all.count - 2]).bak"])
        let copy = try DatabaseQueue(path: dir.appendingPathComponent(try backups()[0]).path)
        XCTAssertGreaterThan(try copy.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM grdb_migrations") ?? 0 }, 0)
        // 0.11.20: a newer copy replaces the old one only once it is written; no temp file is left.
        try pool.write { try $0.execute(sql: "DELETE FROM grdb_migrations WHERE identifier = ?", arguments: [all[all.count - 2]]) }
        try SunPulseDatabase.backupBeforeMigrating(pool, path: path, timeZone: .current)
        XCTAssertEqual(try backups(), ["t.sqlite.pre-\(all[all.count - 3]).bak"])
        XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: dir.path).contains { $0.hasSuffix(".tmp") })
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
        // The 31-day-old day has no summary yet: its live samples are kept until it has one.
        try db.applyRetention(now: t0)
        XCTAssertEqual(try db.count("live_sample"), 3)
        try db.summarizeFinishedDays(now: t0)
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
        XCTAssertNil(pts[0].snapshotPVKW) // grid from the same live reading
    }

    /// Grid and load come from the meters every 5 minutes: the curve keeps the PV read with them.
    func testPowerHistoryKeepsTheMeterSnapshot() throws {
        let db = try SunPulseDatabase.inMemory()
        let empty = EnergyCounters(time: t0, pvKWh: nil, importedKWh: nil, exportedKWh: nil)
        for (i, v) in [(pv: 2.6, snap: 3.0, grid: -1.4, load: 1.6), (pv: 3.5, snap: 2.4, grid: -1.0, load: 1.4)].enumerated() {
            let time = t0.addingTimeInterval(Double(i) * 100)
            let p = SitePower(time: time, pvKW: v.pv, gridKW: v.grid, loadKW: v.load, pvSource: .livedata, gridSource: .meter,
                              snapshotPVKW: v.snap, gridMeasuredAt: time.addingTimeInterval(-60 - Double(i) * 120))
            try db.insertLive(p, live: nil, counters: empty, deviceTime: time)
        }
        let p = try XCTUnwrap(db.powerHistory(from: t0, to: t0.addingTimeInterval(300), step: 300).first)
        XCTAssertEqual(p.pvKW, 3.05, accuracy: 1e-9)
        XCTAssertEqual(p.snapshotPVKW ?? 0, 2.7, accuracy: 1e-9)
        XCTAssertEqual((p.snapshotPVKW ?? 0) + (p.gridKW ?? 0), p.loadKW ?? 0, accuracy: 1e-9)
        XCTAssertEqual(p.gridAgeS, 120)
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

    /// 0.11.4: every gateway read also writes the hourly health record; missing fields stay NULL;
    /// it is kept for 400 days (gateway samples: 7).
    func testGatewayHealthRecord() throws {
        let db = try SunPulseDatabase.inMemory()
        let full = GatewayInfo(serial: "ZT1", model: "PVS6", softwareVersion: "2025.10.20.61846", hardwareVersion: "6.02",
                               uptimeSeconds: 3102, cpuPercent: 31, ramPercent: 6, flashPercent: 73, flashWearPercent: 50)
        let sparse = GatewayInfo(serial: nil, model: nil, softwareVersion: nil, hardwareVersion: nil,
                                 uptimeSeconds: 6702, cpuPercent: nil, ramPercent: nil, flashPercent: 73, flashWearPercent: nil)
        try db.insertGateway(full, at: t0.addingTimeInterval(-30 * 86_400))
        try db.insertGateway(full, at: t0)
        try db.insertGateway(sparse, at: t0.addingTimeInterval(3600))
        let rows = try db.gatewayHealth(since: t0.addingTimeInterval(-60))
        XCTAssertEqual(rows.count, 2)
        XCTAssertEqual(rows[0].cpuPercent, 31); XCTAssertEqual(rows[0].softwareVersion, "2025.10.20.61846")
        XCTAssertEqual(rows[1].uptimeSeconds, 6702)
        XCTAssertNil(rows[1].cpuPercent); XCTAssertNil(rows[1].ramPercent); XCTAssertNil(rows[1].flashWearPercent)
        try db.applyRetention(now: t0.addingTimeInterval(3600))
        XCTAssertEqual(try db.count("gateway_sample"), 2)
        XCTAssertEqual(try db.gatewayHealth(since: .distantPast).count, 3) // the 30-day-old record is kept
        try db.applyRetention(now: t0.addingTimeInterval(371 * 86_400))
        XCTAssertEqual(try db.gatewayHealth(since: .distantPast).count, 2)
    }

    /// Hourly samples: a restart in between shows as uptime shorter than expected, even when it
    /// is larger than the previous value.
    func testRebootsFromTimedSamples() {
        let h: Int64 = 3600
        XCTAssertEqual(SunPulseDatabase.reboots([(0, 1000), (h, 1000 + 3600), (2 * h, 1000 + 7200)]), 0)
        XCTAssertEqual(SunPulseDatabase.reboots([(0, 1000), (h, 3000)]), 1) // restarted 50 min ago: 3000 > 1000
        XCTAssertEqual(SunPulseDatabase.reboots([(0, 5000), (h, 200), (2 * h, 3800)]), 1)
        XCTAssertEqual(SunPulseDatabase.reboots([(0, 5000), (300, 5302)]), 0) // clock jitter
    }

    /// Stored polling values faster than the new defaults are dropped, slower ones kept.
    func testPollSettingsMigration() throws {
        let db = try SunPulseDatabase.inMemory()
        typealias K = SiteSettings.Key
        try db.setSettings([K.liveInterval: "10", K.deviceInterval: "900", K.gatewayInterval: "300",
                            K.probeCapMinutes: "3", K.apiPort: "8790"])
        try db.writer.write { try SunPulseDatabase.dropFasterPollSettings($0) }
        let s = SiteSettings(try db.settings())
        XCTAssertNil(s[K.liveInterval]); XCTAssertEqual(s.liveInterval, 20)
        XCTAssertEqual(s.deviceInterval, 900)
        XCTAssertNil(s[K.gatewayInterval]); XCTAssertEqual(s.gatewayInterval, 3600)
        XCTAssertNil(s[K.probeCapMinutes]); XCTAssertEqual(s.probeCapMinutes, 5)
        XCTAssertEqual(s.apiPort, 8790)
        try db.setSettings([K.liveInterval: "30"])
        try db.writer.write { try SunPulseDatabase.dropFasterPollSettings($0) }
        XCTAssertEqual(SiteSettings(try db.settings()).liveInterval, 30)
    }

    /// 0.11.22: per-panel 15-minute slots from raw samples; idempotent; raw samples are deleted
    /// only once summarized.
    func testPanelSlotsSummarizeAndGuardRetention() throws {
        let db = try SunPulseDatabase.inMemory()
        let t0 = Date(timeIntervalSince1970: 1_795_377_600) // on a 15-minute boundary
        func report(_ minute: Double, kw: Double, heat: Double?, life: Double) throws {
            let t = t0.addingTimeInterval(minute * 60)
            let inv = InverterReading(serial: "E00122000001", model: "AC_Module_Type_H", measuredAt: t, acKW: kw,
                                      acVolts: 240, acAmps: nil, frequencyHz: 60, heatsinkC: heat, lifetimeKWh: life,
                                      dcVolts: nil, dcAmps: nil, dcKW: nil)
            XCTAssertEqual(try db.insertInverters([inv], at: t), 1)
        }
        try report(0, kw: 0.20, heat: 30, life: 100.00)
        try report(5, kw: 0.25, heat: 34, life: 100.02)
        try report(10, kw: 0.30, heat: nil, life: 100.04)
        try report(15, kw: 0.24, heat: 32, life: 100.06)
        // Nothing finished yet at minute 14.
        XCTAssertEqual(try db.summarizePanelSlots(now: t0.addingTimeInterval(14 * 60)), 0)
        // Minute 31: slots 0 and 15 are finished.
        XCTAssertEqual(try db.summarizePanelSlots(now: t0.addingTimeInterval(31 * 60)), 2)
        let rows = try db.panelSlots(from: t0, to: t0.addingTimeInterval(3600))
        XCTAssertEqual(rows.count, 2)
        let a = rows[0]
        XCTAssertEqual(a.samples, 3)
        XCTAssertEqual(a.kwAvg, 0.25, accuracy: 1e-9)
        XCTAssertEqual(a.kwMax, 0.30, accuracy: 1e-9)
        XCTAssertEqual(a.kWh ?? 0, 0.04, accuracy: 1e-9) // first report has no earlier counter
        XCTAssertEqual(a.heatsinkAvg ?? 0, 32, accuracy: 1e-9)
        XCTAssertEqual(a.heatsinkMax, 34)
        XCTAssertEqual(rows[1].kWh ?? 0, 0.02, accuracy: 1e-9) // counter step from the previous slot's report
        // Nothing new: nothing written again.
        XCTAssertEqual(try db.summarizePanelSlots(now: t0.addingTimeInterval(31 * 60)), 0)
        XCTAssertEqual(try db.panelSlots(from: t0, to: t0.addingTimeInterval(3600), serials: ["other"]).count, 0)

        // Retention far in the future: samples after the last summarized slot stay.
        try report(30, kw: 0.2, heat: 30, life: 100.08)
        var r = SunPulseDatabase.Retention(); r.raw = 60
        try db.applyRetention(r, now: t0.addingTimeInterval(86_400))
        XCTAssertEqual(try db.inverterSamples(from: t0, to: t0.addingTimeInterval(3600)).count, 1, "minute 30 is not summarized yet")
        XCTAssertEqual(try db.panelSlots(from: t0, to: t0.addingTimeInterval(3600)).count, 2, "slots are kept")
    }
}
