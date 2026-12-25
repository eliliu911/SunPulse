import Foundation
import GRDB
import SunPulseKit

/// One panel over one 15-minute slot, kept long term (raw inverter samples only live 7 days).
/// The base for multi-day curve comparisons and, later, per-day panel features.
public struct InverterSlotRow: Codable, Sendable, Equatable {
    /// Start of the 15-minute slot, UTC epoch seconds (aligned like `energy_15min`).
    public var slot: Int64
    public var serial: String
    /// Mean and highest AC power of the reports received in the slot (kW).
    public var kwAvg: Double
    public var kwMax: Double
    /// Energy from the lifetime counter: increases between consecutive reports, booked on the slot
    /// of the later report (after a silence that slot holds the energy of the whole silence). nil when no counter increase could be measured in the slot.
    public var kWh: Double?
    /// Heat-sink temperature (°C): mean and highest of the reports that had one.
    public var heatsinkAvg: Double?
    public var heatsinkMax: Double?
    /// Reports received in the slot (normally 3 at a 5-minute device poll).
    public var samples: Int

    public init(slot: Int64, serial: String, kwAvg: Double, kwMax: Double, kWh: Double?, heatsinkAvg: Double?,
                heatsinkMax: Double?, samples: Int) {
        self.slot = slot; self.serial = serial; self.kwAvg = kwAvg; self.kwMax = kwMax; self.kWh = kWh
        self.heatsinkAvg = heatsinkAvg; self.heatsinkMax = heatsinkMax; self.samples = samples
    }
}

extension SunPulseDatabase {
    public static let panelSlotSeconds: Int64 = 900

    /// Folds raw inverter samples of every finished slot after the last summarized one into
    /// `inverter_15min` (idempotent: a slot is replaced, never added to). The first run backfills
    /// whatever raw samples are still on disk. Returns the number of rows written.
    @discardableResult
    public func summarizePanelSlots(now: Date = Date()) throws -> Int {
        let step = Self.panelSlotSeconds
        let finishedEnd = Self.ts(now) / step * step // slots ending at or before this are complete
        return try writer.write { db in
            let last = try Int64.fetchOne(db, sql: "SELECT MAX(slot) FROM inverter_15min")
            let firstRaw = try Int64.fetchOne(db, sql: "SELECT MIN(ts) FROM inverter_sample")
            guard let start = last.map({ $0 + step }) ?? firstRaw.map({ $0 / step * step }), start < finishedEnd else { return 0 }
            let rows = try Row.fetchAll(db, sql: """
                SELECT ts, serial, ac_kw, heatsink_c, lifetime_kwh FROM inverter_sample
                WHERE ts >= ? AND ts < ? ORDER BY serial, ts
                """, arguments: [start, finishedEnd])
            // Each panel's newest counter reading, starting with the one before the range however old
            // it is: a panel that was silent for hours still gets the energy it made meanwhile.
            var newest: [String: (ts: Int64, kwh: Double)] = [:]
            for r in try Row.fetchAll(db, sql: """
                SELECT serial, ts, lifetime_kwh FROM inverter_sample JOIN
                    (SELECT serial, MAX(ts) AS ts FROM inverter_sample WHERE ts < ? AND lifetime_kwh IS NOT NULL GROUP BY serial)
                    USING (serial, ts)
                """, arguments: [start]) { newest[r["serial"]] = (r["ts"], r["lifetime_kwh"]) }
            struct Acc { var n = 0, kwSum = 0.0, kwMax = 0.0, kWh: Double?, tSum = 0.0, tN = 0, tMax: Double? }
            var acc: [Int64: [String: Acc]] = [:]
            for r in rows {
                let ts: Int64 = r["ts"], serial: String = r["serial"], kw: Double = r["ac_kw"]
                let heat: Double? = r["heatsink_c"], life: Double? = r["lifetime_kwh"]
                let slot = ts / step * step
                var a = acc[slot, default: [:]][serial] ?? Acc()
                a.n += 1; a.kwSum += kw; a.kwMax = max(a.kwMax, kw)
                if let heat { a.tSum += heat; a.tN += 1; a.tMax = max(a.tMax ?? heat, heat) }
                if let life {
                    if let p = newest[serial], let step = panelStep(from: p, to: (ts, life)) { a.kWh = (a.kWh ?? 0) + step }
                    newest[serial] = (ts, life)
                }
                acc[slot, default: [:]][serial] = a
            }
            var written = 0
            for (slot, panels) in acc {
                for (serial, a) in panels {
                    try db.execute(sql: """
                        INSERT OR REPLACE INTO inverter_15min
                            (slot, serial, kw_avg, kw_max, kwh, heatsink_avg, heatsink_max, samples)
                        VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                        """, arguments: [slot, serial, a.kwSum / Double(a.n), a.kwMax, a.kWh,
                                         a.tN > 0 ? a.tSum / Double(a.tN) : nil, a.tMax, a.n])
                    written += 1
                }
            }
            return written
        }
    }

    /// Counter step between two reports of one panel, booked on the later one. Within one local day
    /// any step a panel can make in a day counts, however long it was silent; across midnight only a
    /// small one after less than a day (the usual night). nil for counter resets and anything else.
    func panelStep(from a: (ts: Int64, kwh: Double), to b: (ts: Int64, kwh: Double)) -> Double? {
        let d = b.kwh - a.kwh
        guard d >= 0 else { return nil }
        if d < 1, b.ts - a.ts < 86_400 { return d }
        let sameDay = Self.singleDay((a.ts, b.ts), timeZone) != nil
        return sameDay && d < Self.maxPanelDayKWh ? d : nil
    }
    /// More than one panel makes in a day.
    static let maxPanelDayKWh = 5.0

    /// Slots in [from, to), optionally for some panels only, oldest first.
    public func panelSlots(from: Date, to: Date, serials: [String]? = nil) throws -> [InverterSlotRow] {
        try writer.read { db in
            var sql = "SELECT * FROM inverter_15min WHERE slot >= ? AND slot < ?"
            var args: [DatabaseValueConvertible] = [Self.ts(from), Self.ts(to)]
            if let serials, !serials.isEmpty {
                sql += " AND serial IN (\(Array(repeating: "?", count: serials.count).joined(separator: ",")))"
                args += serials
            }
            sql += " ORDER BY slot, serial"
            return try Row.fetchAll(db, sql: sql, arguments: StatementArguments(args)).map {
                InverterSlotRow(slot: $0["slot"], serial: $0["serial"], kwAvg: $0["kw_avg"], kwMax: $0["kw_max"],
                                kWh: $0["kwh"], heatsinkAvg: $0["heatsink_avg"], heatsinkMax: $0["heatsink_max"],
                                samples: $0["samples"])
            }
        }
    }

    /// Raw inverter samples may go only once their slots are summarized: the cut never passes the
    /// end of the last summarized slot (nothing summarized yet: nothing deleted).
    func inverterRetentionCut(_ db: Database, wanted: Int64) throws -> Int64 {
        guard let first = try Int64.fetchOne(db, sql: "SELECT MIN(ts) FROM inverter_sample"), first < wanted else { return wanted }
        guard let last = try Int64.fetchOne(db, sql: "SELECT MAX(slot) FROM inverter_15min") else { return first }
        return min(wanted, last + Self.panelSlotSeconds)
    }
}
