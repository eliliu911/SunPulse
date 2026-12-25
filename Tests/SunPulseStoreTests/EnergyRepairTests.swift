import XCTest
import GRDB
@testable import SunPulseKit
@testable import SunPulseStore

/// 0.11.26: grid energy that arrives after an empty meter answer or an outage, and panel energy
/// made during a long silence — booked right now, and repaired in databases of earlier builds.
final class EnergyRepairTests: XCTestCase {
    let la = TimeZone(identifier: "America/Los_Angeles")!
    let noon = Date(timeIntervalSince1970: 1_795_377_600) // 2026-11-22 12:00 PST, on a 15-minute boundary

    typealias Sample = (at: TimeInterval, pv: Double, imp: Double?, exp: Double?)

    func raw(_ s: Sample) -> EnergyCounters {
        EnergyCounters(time: noon.addingTimeInterval(s.at), pvKWh: s.pv, importedKWh: s.imp, exportedKWh: s.exp)
    }
    func power(_ t: Date) -> SitePower { SitePower(time: t, pvKW: 1, gridKW: nil, loadKW: nil, pvSource: .meter, gridSource: nil) }

    /// What the collector does now.
    func record(_ samples: [Sample]) throws -> SunPulseDatabase {
        let db = try SunPulseDatabase.inMemory(timeZone: la)
        var last: EnergyCounters?
        for s in samples {
            let c = raw(s).continuing(last)
            try db.recordLive(power(c.time), live: nil, counters: c, previous: last)
            last = c
        }
        return db
    }

    /// What builds up to 0.11.25 did: only the sample right before counts, and a gap or a slot is
    /// chosen by the time between those two samples.
    func recordOldWay(_ samples: [Sample]) throws -> SunPulseDatabase {
        let db = try SunPulseDatabase.inMemory(timeZone: la)
        var last: EnergyCounters?
        for s in samples {
            let c = raw(s)
            try db.recordLive(power(c.time), live: nil, counters: c, previous: nil)
            if let p = last {
                let d = Derivation.delta(from: p, to: c)
                try db.writer.write { w in
                    let day = db.dayString(c.time)
                    if c.time.timeIntervalSince(p.time) > SunPulseDatabase.gapThreshold {
                        try w.execute(sql: "INSERT INTO energy_gap VALUES (?, ?, ?, ?, ?)",
                                      arguments: [SunPulseDatabase.ts(p.time), SunPulseDatabase.ts(c.time), d.pvKWh, d.importedKWh, d.exportedKWh])
                        if db.dayString(p.time) == day { try SunPulseDatabase.addToDay(w, day, d) }
                    } else if d != EnergyTotals() {
                        try SunPulseDatabase.addToSlot(w, SunPulseDatabase.ts(Derivation.quarterHourStart(c.time)), d)
                        try SunPulseDatabase.addToDay(w, day, d)
                    }
                }
            }
            last = c
        }
        return db
    }

    /// Every energy row that holds anything, rounded, as text.
    func booked(_ db: SunPulseDatabase) throws -> [String] {
        try db.writer.read { r in
            try [("energy_15min", "slot"), ("energy_daily", "day"), ("energy_gap", "start_ts")].flatMap { t, k in
                try Row.fetchAll(r, sql: "SELECT * FROM \(t) WHERE pv_kwh + imported_kwh + exported_kwh > 1e-6 ORDER BY \(k)").map { x in
                    let key: DatabaseValue = x[k]
                    return "\(t) \(key) " + ["pv_kwh", "imported_kwh", "exported_kwh"].map { String(format: "%.4f", x[$0] as Double) }.joined(separator: " ")
                }
            }
        }
    }

    /// Meters missing for a few minutes, an outage within the day whose meters come back late, and
    /// one across midnight.
    var story: [Sample] {
        [(0, 10, 100, 50), (300, 10.1, 100.1, 50.2),
         (320, 10.12, nil, nil), (600, 10.2, nil, nil), (620, 10.21, 100.3, 50.5),       // empty meter list
         (640, 10.22, 100.3, 50.5),
         (640 + 7200, 13, 100.3, 50.5), (640 + 7220, 13.01, 101.3, 52),                  // 2 h outage, meters 20 s later
         (640 + 7500, 13.1, 101.4, 52.1),
         (5 * 3600, 13.5, 102, 52.2),                                                    // 2.7 h outage, meters at once
         (5 * 3600 + 20, 13.5, 102, 52.2),
         (13.5 * 3600, 13.5, 102, 52.2), (13.5 * 3600 + 20, 13.5, nil, nil),             // 8.5 h across midnight,
         (13.5 * 3600 + 320, 13.5, 110, 52.2), (13.5 * 3600 + 620, 13.5, 110.04, 52.2)]  // meters empty at first
    }

    func testGridEnergyIsNeitherLostNorMisplaced() throws {
        let db = try record(story)
        let all = try db.energyGaps(from: noon, to: noon.addingTimeInterval(86_400))
        XCTAssertEqual(all.map { ($0.importedKWh * 100).rounded() / 100 }, [1.0, 0.6, 8.0])
        XCTAssertEqual(all.map { ($0.exportedKWh * 100).rounded() / 100 }, [1.5, 0.1, 0.0])
        let days = try db.energy(.day)
        // 22 Nov: everything up to the night outage. 23 Nov: only what came after it.
        XCTAssertEqual(days.first { $0.period == "2026-11-22" }?.importedKWh ?? 0, 2.0, accuracy: 1e-6)
        XCTAssertEqual(days.first { $0.period == "2026-11-22" }?.exportedKWh ?? 0, 2.2, accuracy: 1e-6)
        XCTAssertEqual(days.first { $0.period == "2026-11-23" }?.importedKWh ?? 0, 0.04, accuracy: 1e-6)
        // Slots plus gaps are the whole counter difference: nothing lost.
        let slots = try db.energySlots(from: noon, to: noon.addingTimeInterval(86_400))
        XCTAssertEqual(slots.reduce(0) { $0 + $1.totals.importedKWh } + all.reduce(0) { $0 + $1.importedKWh }, 10.04, accuracy: 1e-6)
        XCTAssertEqual(slots.reduce(0) { $0 + $1.totals.exportedKWh } + all.reduce(0) { $0 + $1.exportedKWh }, 2.2, accuracy: 1e-6)
    }

    /// The repaired database of an old build equals what this build would have written.
    func testRepairMatchesTheNewBooking() throws {
        let old = try recordOldWay(story), new = try record(story)
        XCTAssertNotEqual(try booked(old), try booked(new))
        try old.writer.write { try SunPulseDatabase.repairGridEnergy($0, timeZone: self.la) }
        XCTAssertEqual(try booked(old), try booked(new))
    }

    func testLastCountersLookPastSamplesWithoutMeters() throws {
        let db = try SunPulseDatabase.inMemory(timeZone: la)
        for s: Sample in [(0, 10, 100, 50), (20, 10.1, 100.2, 50), (40, 10.2, 100.2, 50), (60, 10.3, nil, nil)] {
            try db.recordLive(power(noon.addingTimeInterval(s.at)), live: nil, counters: raw(s), previous: nil)
        }
        let c = try XCTUnwrap(db.lastCounters())
        XCTAssertEqual(c.time, noon.addingTimeInterval(60))
        XCTAssertEqual(c.pvKWh, 10.3)
        XCTAssertEqual(c.importedKWh, 100.2)
        XCTAssertEqual(c.gridTime, noon.addingTimeInterval(20)) // when that reading first arrived
    }

    // MARK: Panels

    func report(_ db: SunPulseDatabase, hour: Double, life: Double, serial: String = "E00122000001") throws {
        let t = noon.addingTimeInterval(hour * 3600)
        let inv = InverterReading(serial: serial, model: "AC_Module_Type_H", measuredAt: t, acKW: 0.2, acVolts: 240, acAmps: nil,
                                  frequencyHz: 60, heatsinkC: 30, lifetimeKWh: life, dcVolts: nil, dcAmps: nil, dcKW: nil)
        try db.insertInverters([inv], at: t)
    }

    func testPanelSlotsKeepTheEnergyOfALongSilence() throws {
        let db = try SunPulseDatabase.inMemory(timeZone: la)
        try report(db, hour: 0, life: 100); try report(db, hour: 0.1, life: 100.02)
        try db.summarizePanelSlots(now: noon.addingTimeInterval(1800))
        try report(db, hour: 2.5, life: 100.42)                       // silent for 2.4 h, folded in a later run
        try db.summarizePanelSlots(now: noon.addingTimeInterval(3 * 3600))
        try report(db, hour: 20, life: 100.47)                        // next morning
        try report(db, hour: 20.1, life: 100.49)
        try report(db, hour: 20 + 72, life: 103)                      // three days away: whose day is it?
        try db.summarizePanelSlots(now: noon.addingTimeInterval(100 * 3600))
        let rows = try db.panelSlots(from: noon, to: noon.addingTimeInterval(200 * 3600))
        XCTAssertEqual(rows.map { (($0.kWh ?? -1) * 100).rounded() / 100 }, [0.02, 0.40, 0.07, -1])
        let day = rows.prefix(2).reduce(0) { $0 + ($1.kWh ?? 0) }
        XCTAssertEqual(day, try XCTUnwrap(db.panelEnergy(day: "2026-11-22").first).kWh, accuracy: 1e-6)
    }

    func testRepairPanelSlotsFillsUpToTheDailyTotal() throws {
        let db = try SunPulseDatabase.inMemory(timeZone: la)
        try db.writer.write { w in
            func slot(_ s: String, _ hour: Double, _ kWh: Double?) throws {
                try w.execute(sql: "INSERT INTO inverter_15min VALUES (?, ?, 0.2, 0.2, ?, 30, 30, 3)",
                              arguments: [SunPulseDatabase.ts(noon.addingTimeInterval(hour * 3600)), s, kWh])
            }
            try slot("A", -4, 0.1); try slot("A", -3.75, 0.1); try slot("A", 2, 0.05); try slot("A", 2.25, 0.05) // silent at midday
            try slot("B", -3, nil); try slot("B", -2.75, 0.2)                                                    // late first report
            try slot("C", 0, 0.3)                                                                               // nothing missing
            try slot("A", 24, 0.1)                                                                              // today: still open
            for (s, d, k) in [("A", "2026-11-22", 0.7), ("B", "2026-11-22", 0.26), ("C", "2026-11-22", 0.3), ("A", "2026-11-23", 0.5)] {
                try w.execute(sql: "INSERT INTO inverter_daily VALUES (?, ?, ?)", arguments: [s, d, k])
            }
            try SunPulseDatabase.repairPanelSlots(w, timeZone: la)
            try SunPulseDatabase.repairPanelSlots(w, timeZone: la) // again: nothing left to do
        }
        func kWh(_ s: String) throws -> [Double] {
            try db.panelSlots(from: noon.addingTimeInterval(-86_400), to: noon.addingTimeInterval(2 * 86_400), serials: [s]).map { (($0.kWh ?? 0) * 100).rounded() / 100 }
        }
        XCTAssertEqual(try kWh("A"), [0.1, 0.1, 0.45, 0.05, 0.1])
        XCTAssertEqual(try kWh("B"), [0.06, 0.2])
        XCTAssertEqual(try kWh("C"), [0.3])
    }
}
