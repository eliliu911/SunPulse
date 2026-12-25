import Foundation
import GRDB
import SunPulseKit

/// One-time repairs of energy that builds before 0.11.26 lost or booked in the wrong place, worked
/// out again from the counters still on disk (migration v13).
extension SunPulseDatabase {
    /// Grid import / export. Earlier builds compared each live sample only with the one right before
    /// it. When the gateway answered without meters, the energy until they came back was lost; after
    /// an outage, all of its grid energy landed in the 15 minutes (and on the day) in which the
    /// meters answered again. Replays the counters of the live samples (30 days), finds where the
    /// old booking differs from `addEnergy` today, and moves exactly that energy. It takes for granted
    /// that an old build did the booking: run it once per database, from the migration only.
    static func repairGridEnergy(_ db: Database, timeZone tz: TimeZone) throws {
        enum Place: Equatable { case slot(Int64), gap(Int64) }
        struct Booking { var place: Place; var energy: EnergyTotals }
        struct Reading { var imported: Double?, exported: Double? }
        func delta(_ a: Reading, _ b: Reading) -> EnergyTotals {
            EnergyTotals(importedKWh: Derivation.delta(from: a.imported, to: b.imported),
                         exportedKWh: Derivation.delta(from: a.exported, to: b.exported))
        }
        func some(_ e: EnergyTotals) -> Bool { e.importedKWh > 0 || e.exportedKWh > 0 }

        var undo: [Booking] = [], book: [Booking] = []
        var previous: (ts: Int64, reading: Reading)?     // the sample right before (what old builds used)
        var known: (since: Int64, reading: Reading)?     // the last known reading and when it arrived
        let samples = try Row.fetchCursor(db, sql: "SELECT ts, imported_kwh, exported_kwh FROM live_sample ORDER BY ts")
        while let r = try samples.next() {
            let ts: Int64 = r["ts"]
            let now = Reading(imported: r["imported_kwh"], exported: r["exported_kwh"])
            defer { previous = (ts, now) }
            guard let k = known, let p = previous else {
                if now.imported != nil || now.exported != nil { known = (ts, now) }
                continue
            }
            let carried = Reading(imported: now.imported ?? k.reading.imported, exported: now.exported ?? k.reading.exported)
            let old = delta(p.reading, now), new = delta(k.reading, carried)
            if some(old) || some(new) {
                let oldPlace: Place = Double(ts - p.ts) > gapThreshold ? .gap(p.ts) : .slot(ts)
                let newPlace: Place = try gapSince(db, k.since, before: ts).map { .gap($0.start) } ?? .slot(ts)
                if old != new || oldPlace != newPlace {
                    undo.append(Booking(place: oldPlace, energy: old)); book.append(Booking(place: newPlace, energy: new))
                }
            }
            if carried.imported != k.reading.imported || carried.exported != k.reading.exported { known = (ts, carried) }
        }

        func apply(_ b: Booking, sign: Double) throws {
            guard some(b.energy) else { return }
            let e = EnergyTotals(importedKWh: sign * b.energy.importedKWh, exportedKWh: sign * b.energy.exportedKWh)
            switch b.place {
            case .slot(let ts):
                let at = Date(timeIntervalSince1970: TimeInterval(ts))
                try addToSlot(db, Self.ts(Derivation.quarterHourStart(at)), e)
                try addToDay(db, dayString(at, tz), e)
            case .gap(let start):
                guard let end = try Int64.fetchOne(db, sql: "SELECT end_ts FROM energy_gap WHERE start_ts = ?", arguments: [start]) else { return }
                try addToGap(db, start, e)
                if let day = singleDay((start, end), tz) { try addToDay(db, day, e) }
            }
        }
        for b in undo { try apply(b, sign: -1) }
        for b in book { try apply(b, sign: 1) }
        // Adding and subtracting may leave a hair below zero where nothing is left.
        for t in ["energy_15min", "energy_daily", "energy_gap"] {
            try db.execute(sql: """
                UPDATE \(t) SET imported_kwh = MAX(0, imported_kwh), exported_kwh = MAX(0, exported_kwh)
                WHERE imported_kwh < 0 OR exported_kwh < 0
                """)
        }
    }

    /// Per-panel 15-minute energy. Earlier builds dropped what a panel made while it was silent for
    /// more than an hour, although `inverter_daily` has it. Adds the difference to the panel's first
    /// slot after its longest daytime silence (or its first slot of the day). Only days whose slots
    /// are complete; the curves (average power) are not touched.
    static func repairPanelSlots(_ db: Database, timeZone tz: TimeZone) throws {
        struct Key: Hashable { var serial: String, day: String }
        guard let newest = try Int64.fetchOne(db, sql: "SELECT MAX(slot) FROM inverter_15min") else { return }
        let lastDay = dayString(Date(timeIntervalSince1970: TimeInterval(newest)), tz)
        var slots: [Key: [(slot: Int64, kWh: Double)]] = [:]
        let rows = try Row.fetchCursor(db, sql: "SELECT serial, slot, kwh FROM inverter_15min ORDER BY serial, slot")
        while let r = try rows.next() {
            let slot: Int64 = r["slot"]
            let day = dayString(Date(timeIntervalSince1970: TimeInterval(slot)), tz)
            slots[Key(serial: r["serial"], day: day), default: []].append((slot, r["kwh"] ?? 0))
        }
        for r in try Row.fetchAll(db, sql: "SELECT serial, day, kwh FROM inverter_daily WHERE day < ?", arguments: [lastDay]) {
            let serial: String = r["serial"], daily: Double = r["kwh"]
            guard let own = slots[Key(serial: serial, day: r["day"])], let first = own.first else { continue }
            let missing = daily - own.reduce(0) { $0 + $1.kWh }
            guard missing > 0.001, missing < maxPanelDayKWh else { continue }
            let silence = zip(own, own.dropFirst()).max { $0.1.slot - $0.0.slot < $1.1.slot - $1.0.slot }
            let target = silence.flatMap { $0.1.slot - $0.0.slot >= 3600 ? $0.1.slot : nil } ?? first.slot
            try db.execute(sql: "UPDATE inverter_15min SET kwh = COALESCE(kwh, 0) + ? WHERE serial = ? AND slot = ?",
                           arguments: [missing, serial, target])
        }
    }
}
