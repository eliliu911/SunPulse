import Foundation
import GRDB
import SunPulseKit

/// Cached facts about one finished local day (`day_summary`).
public struct DaySummary: Codable, Sendable, Equatable {
    public var day: String
    public var peakPVKW: Double?
    public var peakTs: Int64?
    public var dataFrom: Int64?
    public var dataTo: Int64?
    public var missingMinutes: Int
    public var gapMinutes: Int
}

/// One panel's energy on one day.
public struct PanelEnergyRow: Codable, Sendable, Equatable {
    public var serial: String
    public var kWh: Double
    public var groupID: Int64?
}

extension SunPulseDatabase {
    func daySummary(_ db: Database, _ day: String) throws -> DaySummary? {
        try Row.fetchOne(db, sql: "SELECT * FROM day_summary WHERE day = ?", arguments: [day]).map(Self.summary)
    }

    static func summary(_ r: Row) -> DaySummary {
        DaySummary(day: r["day"], peakPVKW: r["peak_pv_kw"], peakTs: r["peak_ts"], dataFrom: r["data_from"],
                   dataTo: r["data_to"], missingMinutes: r["missing_min"], gapMinutes: r["gap_min"])
    }

    public func daySummaries(from: String, to: String) throws -> [DaySummary] {
        try writer.read { db in
            try Row.fetchAll(db, sql: "SELECT * FROM day_summary WHERE day >= ? AND day < ? ORDER BY day",
                             arguments: [from, to]).map(Self.summary)
        }
    }

    /// Writes `day_summary` for finished days that still have live samples and no summary yet.
    /// Cheap and idempotent: run at start and with the hourly maintenance. Returns days written.
    @discardableResult
    public func summarizeFinishedDays(now: Date = Date()) throws -> Int {
        let today = dayString(now)
        return try writer.write { db in
            guard let first: Int64 = try Int64.fetchOne(db, sql: "SELECT MIN(ts) FROM live_sample") else { return 0 }
            var cal = Calendar(identifier: .gregorian); cal.timeZone = timeZone
            var day = cal.startOfDay(for: Date(timeIntervalSince1970: TimeInterval(first)))
            var written = 0
            while true {
                let name = dayString(day)
                guard name < today else { break }
                let exists = try Bool.fetchOne(db, sql: "SELECT 1 FROM day_summary WHERE day = ?", arguments: [name]) ?? false
                if !exists, let b = dayBounds(name) {
                    var row = EnergyRow(period: name, pvKWh: 0, importedKWh: 0, exportedKWh: 0, loadKWh: 0)
                    try coverage(db, &row, start: b.0, end: b.1)
                    let peak = try Row.fetchOne(db, sql: """
                        SELECT pv_kw, ts FROM live_sample WHERE ts >= ? AND ts < ? ORDER BY pv_kw DESC LIMIT 1
                        """, arguments: [b.0, b.1])
                    try db.execute(sql: """
                        INSERT INTO day_summary (day, peak_pv_kw, peak_ts, data_from, data_to, missing_min, gap_min)
                        VALUES (?, ?, ?, ?, ?, ?, ?)
                        """, arguments: [name, peak?["pv_kw"] as Double?, peak?["ts"] as Int64?, row.dataFrom, row.dataTo,
                                         row.missingMinutes ?? 0, row.gapMinutes ?? 0])
                    written += 1
                }
                guard let next = cal.date(byAdding: .day, value: 1, to: day) else { break }
                day = next
            }
            return written
        }
    }

    /// Highest PV power in [from, to) (local days): cached finished days plus live samples.
    public func peakPV(fromDay: String, toDay: String) throws -> (kW: Double, ts: Int64)? {
        try writer.read { db in
            var best: (Double, Int64)?
            for r in try Row.fetchAll(db, sql: """
                SELECT peak_pv_kw, peak_ts FROM day_summary WHERE day >= ? AND day < ? AND peak_pv_kw IS NOT NULL
                ORDER BY peak_pv_kw DESC LIMIT 1
                """, arguments: [fromDay, toDay]) {
                best = (r["peak_pv_kw"], r["peak_ts"])
            }
            if let a = dayBounds(fromDay)?.0, let b = dayBounds(toDay)?.0,
               let r = try Row.fetchOne(db, sql: """
                SELECT pv_kw, ts FROM live_sample WHERE ts >= ? AND ts < ?
                  AND ts >= COALESCE((SELECT MAX(peak_ts) FROM day_summary), 0)
                ORDER BY pv_kw DESC LIMIT 1
                """, arguments: [a, b]),
               let kw: Double = r["pv_kw"], best == nil || kw > best!.0 {
                best = (kw, r["ts"])
            }
            return best.map { (kW: $0.0, ts: $0.1) }
        }
    }

    /// Energy per panel on one local day, with the panel's array.
    public func panelEnergy(day: String) throws -> [PanelEnergyRow] {
        try writer.read { db in
            try Row.fetchAll(db, sql: """
                SELECT d.serial, d.kwh, v.roof FROM inverter_daily d
                LEFT JOIN device v ON v.serial = d.serial
                WHERE d.day = ? ORDER BY d.serial
                """, arguments: [day]).map {
                PanelEnergyRow(serial: $0["serial"], kWh: $0["kwh"], groupID: ($0["roof"] as String?).flatMap(Int64.init))
            }
        }
    }

    /// First and last live sample ever recorded (the first may be past retention: from the day summaries).
    public func recorded() throws -> (from: Date, until: Date)? {
        try writer.read { db in
            guard let r = try Row.fetchOne(db, sql: "SELECT MIN(ts) AS a, MAX(ts) AS b FROM live_sample"),
                  let a: Int64 = r["a"], let b: Int64 = r["b"] else { return nil }
            let first = try Int64.fetchOne(db, sql: "SELECT MIN(data_from) FROM day_summary") ?? a
            return (Date(timeIntervalSince1970: TimeInterval(min(a, first))), Date(timeIntervalSince1970: TimeInterval(b)))
        }
    }

    /// Energy in [from, to) for a comparison; nil when it is not known well enough (`EnergyComparison`).
    public func comparableEnergy(from: Date, to: Date, recorded: (from: Date, until: Date)) throws -> EnergyTotals? {
        EnergyComparison.energy(from: from, to: to, slots: try energySlots(from: from, to: to),
                                gaps: try energyGaps(from: from, to: to).map {
                                    ($0.from, $0.to, EnergyTotals(pvKWh: $0.pvKWh, importedKWh: $0.importedKWh, exportedKWh: $0.exportedKWh))
                                }, recordedFrom: recorded.from, recordedUntil: recorded.until)
    }
}
