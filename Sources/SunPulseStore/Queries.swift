import Foundation
import GRDB
import SunPulseKit

// Language-neutral rows returned to the API. Times are UTC epoch seconds.

public struct LiveRow: Codable, Sendable, Equatable {
    public var ts: Int64
    public var pvKW: Double
    public var gridKW: Double?
    public var loadKW: Double?
    public var pvSource: String
    public var gridSource: String?
    public var essKW: Double?
    public var soc: Double?
    public var pvLifetimeKWh: Double?
    public var importedLifetimeKWh: Double?
    public var exportedLifetimeKWh: Double?
    /// Gateway clock at this sample (may be hours off); `ts` is the Mac's receive time.
    public var deviceTs: Int64?
    /// Round trip of the live poll in milliseconds.
    public var latencyMs: Int?
    /// PV in the same meter snapshot as grid / load (when grid comes from the meters).
    public var snapshotPVKW: Double?
    /// Age of the grid / load meter reading in seconds (gateway clock, so its offset cancels out).
    public var gridAgeS: Int64?
}

public struct MeterRow: Codable, Sendable, Equatable {
    public var ts: Int64
    public var serial: String
    public var kind: String
    public var measuredAt: Int64?
    public var totalKW: Double
    public var l1KW: Double?
    public var l2KW: Double?
    public var reactiveKVar: Double?
    public var apparentKVA: Double?
    public var powerFactor: Double?
    public var l1nVolts: Double?
    public var l2nVolts: Double?
    public var l12Volts: Double?
    public var l1Amps: Double?
    public var l2Amps: Double?
    public var frequencyHz: Double?
    public var importedKWh: Double?
    public var exportedKWh: Double?
    public var netKWh: Double?
    /// Live only (not stored): CT scale factor and meter model from the last device poll.
    public var ctScaleFactor: Double?
    public var model: String?
}

public struct InverterRow: Codable, Sendable, Equatable {
    public var ts: Int64
    public var serial: String
    public var model: String?
    public var measuredAt: Int64?
    public var acKW: Double
    public var acVolts: Double?
    public var acAmps: Double?
    public var frequencyHz: Double?
    public var heatsinkC: Double?
    public var dcVolts: Double?
    public var dcAmps: Double?
    public var dcKW: Double?
    public var lifetimeKWh: Double?
    /// Lifetime counter increase since the start of the local day.
    public var todayKWh: Double?
    public var firstSeen: Int64?
    /// Last time the gateway listed this panel (ts = its last new report).
    public var lastSeen: Int64?
    public var roof: String?
    /// producing | sleeping | low | offline (set by the API).
    public var status: String?
}

public struct PanelDayRow: Codable, Sendable, Equatable {
    public var day: String
    public var kWh: Double
}

/// `/inverters/{serial}/history`: power curve plus daily energy.
public struct PanelHistory: Codable, Sendable, Equatable {
    public var power: [InverterPoint]
    public var daily: [PanelDayRow]
    public init(power: [InverterPoint], daily: [PanelDayRow]) { self.power = power; self.daily = daily }
}

public struct InverterPoint: Codable, Sendable, Equatable {
    public var ts: Int64
    public var kW: Double
    /// Microinverter heat-sink temperature (°C), averaged over the bucket; nil without a reading.
    public var heatsinkC: Double?
    public init(ts: Int64, kW: Double, heatsinkC: Double? = nil) { self.ts = ts; self.kW = kW; self.heatsinkC = heatsinkC }
}

/// One hourly gateway health record (any field may be missing on a firmware that lacks it).
public struct GatewayHealthRow: Codable, Sendable, Equatable {
    public var ts: Int64
    public var uptimeSeconds: Double?
    public var cpuPercent: Double?
    public var ramPercent: Double?
    public var flashPercent: Double?
    public var flashWearPercent: Double?
    public var softwareVersion: String?
    public init(ts: Int64, uptimeSeconds: Double?, cpuPercent: Double?, ramPercent: Double?, flashPercent: Double?,
                flashWearPercent: Double?, softwareVersion: String?) {
        self.ts = ts; self.uptimeSeconds = uptimeSeconds; self.cpuPercent = cpuPercent; self.ramPercent = ramPercent
        self.flashPercent = flashPercent; self.flashWearPercent = flashWearPercent; self.softwareVersion = softwareVersion
    }
}

public struct GatewayRow: Codable, Sendable, Equatable {
    public var ts: Int64
    public var model: String?
    public var softwareVersion: String?
    public var hardwareVersion: String?
    public var uptimeSeconds: Double?
    public var cpuPercent: Double?
    public var ramPercent: Double?
    public var flashPercent: Double?
    public var flashWearPercent: Double?
    /// Live only (not stored): the gateway serial masked to its last 4 characters.
    public var serialMasked: String?
}

public struct PowerPoint: Codable, Sendable, Equatable {
    public var ts: Int64
    public var pvKW: Double
    public var gridKW: Double?
    public var loadKW: Double?
    public var samples: Int
    /// PV of the meter snapshots that grid and load belong to (see `SitePower.snapshotPVKW`).
    public var snapshotPVKW: Double?
    /// Average age of the grid / load readings in seconds.
    public var gridAgeS: Int64?
}

public struct EnergyRow: Codable, Sendable, Equatable {
    /// `YYYY-MM-DD`, `YYYY-MM` or `YYYY` in the database's time zone.
    public var period: String
    public var pvKWh: Double
    public var importedKWh: Double
    public var exportedKWh: Double
    public var loadKWh: Double
    /// Days only: first / last sample of the day (epoch s) and minutes whose energy is not in the
    /// totals (before the first sample; after the last one for finished days). Gaps inside the day
    /// are in the totals (counter differences) and only listed in `gapMinutes`.
    public var dataFrom: Int64? = nil
    public var dataTo: Int64? = nil
    public var missingMinutes: Int? = nil
    public var gapMinutes: Int? = nil

    public init(period: String, pvKWh: Double, importedKWh: Double, exportedKWh: Double, loadKWh: Double) {
        self.period = period; self.pvKWh = pvKWh; self.importedKWh = importedKWh
        self.exportedKWh = exportedKWh; self.loadKWh = loadKWh
    }
}

/// Energy across a stretch without samples: known in total, not per hour.
public struct EnergyGapRow: Codable, Sendable, Equatable {
    public var from: Int64
    public var to: Int64
    public var pvKWh: Double
    public var importedKWh: Double
    public var exportedKWh: Double
}

public struct EnergySlotRow: Codable, Sendable, Equatable {
    /// Start of the 15-minute slot, UTC epoch seconds.
    public var slot: Int64
    public var pvKWh: Double
    public var importedKWh: Double
    public var exportedKWh: Double
    public var loadKWh: Double
}

public struct AlertRow: Codable, Sendable, Equatable {
    public var id: Int64
    public var code: String
    public var level: String
    public var deviceSerial: String?
    public var params: [String: String]
    public var raisedAt: Int64
    public var resolvedAt: Int64?
    /// pending | active | acknowledged | resolved
    public var status: String = "active"
    /// When the condition began (≤ raisedAt, which is when the alert opened).
    public var startedAt: Int64?
    public var ackedAt: Int64?
    /// Reminders stop until then; with muteKind "recovery" until it resolves.
    public var mutedUntil: Int64?
    public var muteKind: String?
    /// Recovered, waiting out the debounce.
    public var clearingSince: Int64?
    /// Grouped under this alert (gateway offline).
    public var parentID: Int64?
    public var updatedAt: Int64?

    public init(id: Int64, code: String, level: String, deviceSerial: String?, params: [String: String], raisedAt: Int64,
                resolvedAt: Int64?, status: String = "active", startedAt: Int64? = nil, ackedAt: Int64? = nil,
                mutedUntil: Int64? = nil, muteKind: String? = nil, clearingSince: Int64? = nil, parentID: Int64? = nil,
                updatedAt: Int64? = nil) {
        self.id = id; self.code = code; self.level = level; self.deviceSerial = deviceSerial; self.params = params
        self.raisedAt = raisedAt; self.resolvedAt = resolvedAt; self.status = status; self.startedAt = startedAt
        self.ackedAt = ackedAt; self.mutedUntil = mutedUntil; self.muteKind = muteKind; self.clearingSince = clearingSince
        self.parentID = parentID; self.updatedAt = updatedAt
    }
}

public enum EnergyPeriod: String, Sendable, CaseIterable { case day, month, year }

extension SunPulseDatabase {
    public func latestLive() throws -> LiveRow? {
        try writer.read { db in
            try Row.fetchOne(db, sql: "SELECT * FROM live_sample ORDER BY ts DESC LIMIT 1").map(Self.liveRow)
        }
    }

    /// Newest sample of every meter.
    public func latestMeters() throws -> [MeterRow] {
        try writer.read { db in
            try Row.fetchAll(db, sql: """
                SELECT m.* FROM meter_sample m
                JOIN (SELECT serial, MAX(ts) AS ts FROM meter_sample GROUP BY serial) l
                  ON l.serial = m.serial AND l.ts = m.ts
                ORDER BY m.serial
                """).map { r in
                MeterRow(ts: r["ts"], serial: r["serial"], kind: r["kind"], measuredAt: r["measured_at"],
                         totalKW: r["total_kw"], l1KW: r["l1_kw"], l2KW: r["l2_kw"], reactiveKVar: r["kvar"],
                         apparentKVA: r["kva"], powerFactor: r["pf"], l1nVolts: r["l1n_v"], l2nVolts: r["l2n_v"],
                         l12Volts: r["l12_v"], l1Amps: r["l1_a"], l2Amps: r["l2_a"], frequencyHz: r["hz"],
                         importedKWh: r["imported_kwh"], exportedKWh: r["exported_kwh"], netKWh: r["net_kwh"])
            }
        }
    }

    /// The panel inventory: every inverter ever seen, with its last known reading (kept when the
    /// gateway stops listing panels at night) and today's energy from lifetime-counter differences.
    public func latestInverters(now: Date = Date()) throws -> [InverterRow] {
        let today = dayString(now)
        return try writer.read { db in
            try Row.fetchAll(db, sql: """
                SELECT d.*, COALESCE(e.kwh, 0) AS today_kwh FROM device d
                LEFT JOIN inverter_daily e ON e.serial = d.serial AND e.day = ?
                WHERE d.type = 'inverter' ORDER BY d.serial
                """, arguments: [today]).map { r in
                InverterRow(ts: r["last_report"] ?? r["last_seen"], serial: r["serial"], model: r["model"],
                            measuredAt: r["last_measured_at"], acKW: r["last_ac_kw"] ?? 0, acVolts: r["last_ac_v"],
                            acAmps: nil, frequencyHz: r["last_hz"], heatsinkC: r["last_heatsink_c"],
                            dcVolts: r["last_dc_v"], dcAmps: r["last_dc_a"], dcKW: nil,
                            lifetimeKWh: r["last_lifetime_kwh"], todayKWh: r["today_kwh"],
                            firstSeen: r["first_seen"], lastSeen: r["last_seen"], roof: r["roof"], status: nil)
            }
        }
    }

    /// Daily energy of one panel for local days `from`…`to` (YYYY-MM-DD, inclusive).
    public func panelDaily(serial: String, from: String, to: String) throws -> [PanelDayRow] {
        try writer.read { db in
            try Row.fetchAll(db, sql: """
                SELECT day, kwh FROM inverter_daily WHERE serial = ? AND day >= ? AND day <= ? ORDER BY day
                """, arguments: [serial, from, to]).map { PanelDayRow(day: $0["day"], kWh: $0["kwh"]) }
        }
    }

    /// Start of the current daytime run: the first live sample above `thresholdKW` after the last one
    /// at or below it. nil when the latest sample is not above the threshold.
    public func daytimeSince(thresholdKW: Double) throws -> Date? {
        try writer.read { db in
            let lastDark = try Int64.fetchOne(db, sql: "SELECT MAX(ts) FROM live_sample WHERE pv_kw <= ?",
                                              arguments: [thresholdKW])
            let first = try Int64.fetchOne(db, sql: "SELECT MIN(ts) FROM live_sample WHERE pv_kw > ? AND ts > ?",
                                           arguments: [thresholdKW, lastDark ?? 0])
            return first.map { Date(timeIntervalSince1970: TimeInterval($0)) }
        }
    }

    /// One inverter's AC power averaged into `step`-second buckets.
    public func inverterHistory(serial: String, from: Date, to: Date, step: Int) throws -> [InverterPoint] {
        let step = max(60, step)
        return try writer.read { db in
            try Row.fetchAll(db, sql: """
                SELECT (ts / ?) * ? AS bucket, AVG(ac_kw) AS kw, AVG(heatsink_c) AS c FROM inverter_sample
                WHERE serial = ? AND ts >= ? AND ts < ? GROUP BY bucket ORDER BY bucket
                """, arguments: [step, step, serial, Self.ts(from), Self.ts(to)]).map {
                InverterPoint(ts: $0["bucket"], kW: $0["kw"], heatsinkC: $0["c"])
            }
        }
    }

    /// Raw inverter reports in [from, to): time → serial → kW (reports of all panels share a time).
    public func inverterSamples(from: Date, to: Date) throws -> [Date: [String: Double]] {
        try writer.read { db in
            var out: [Date: [String: Double]] = [:]
            for r in try Row.fetchAll(db, sql: """
                SELECT ts, serial, ac_kw FROM inverter_sample WHERE ts >= ? AND ts < ? ORDER BY ts
                """, arguments: [Self.ts(from), Self.ts(to)]) {
                out[Date(timeIntervalSince1970: TimeInterval(r["ts"] as Int64)), default: [:]][r["serial"]] = r["ac_kw"]
            }
            return out
        }
    }

    /// Median AC power across all inverters per `step`-second bucket (each inverter averaged first).
    public func inverterMedianHistory(from: Date, to: Date, step: Int) throws -> [InverterPoint] {
        let step = max(60, step)
        let rows = try writer.read { db in
            try Row.fetchAll(db, sql: """
                SELECT (ts / ?) * ? AS bucket, serial, AVG(ac_kw) AS kw FROM inverter_sample
                WHERE ts >= ? AND ts < ? GROUP BY bucket, serial
                """, arguments: [step, step, Self.ts(from), Self.ts(to)])
        }
        var byBucket: [Int64: [Double]] = [:]
        for r in rows { byBucket[r["bucket"], default: []].append(r["kw"]) }
        return byBucket.keys.sorted().compactMap { b in
            PanelAnalysis.median(byBucket[b]!).map { InverterPoint(ts: b, kW: $0) }
        }
    }

    /// Receive time of each inverter's newest report (samples are stored only when the report changes).
    public func lastInverterReports() throws -> [String: Date] {
        try writer.read { db in
            var out: [String: Date] = [:]
            for r in try Row.fetchAll(db, sql: "SELECT serial, last_report FROM device WHERE type = 'inverter' AND last_report IS NOT NULL") {
                out[r["serial"]] = Date(timeIntervalSince1970: TimeInterval(r["last_report"] as Int64))
            }
            return out
        }
    }

    public func latestGateway() throws -> GatewayRow? {
        try writer.read { db in
            try Row.fetchOne(db, sql: "SELECT * FROM gateway_sample ORDER BY ts DESC LIMIT 1").map { r in
                GatewayRow(ts: r["ts"], model: r["model"], softwareVersion: r["sw_rev"], hardwareVersion: r["hw_rev"],
                           uptimeSeconds: r["uptime_s"], cpuPercent: r["cpu_pct"], ramPercent: r["ram_pct"],
                           flashPercent: r["flash_pct"], flashWearPercent: r["flash_wear_pct"])
            }
        }
    }

    /// Averages of live samples in `step`-second buckets within [from, to).
    public func powerHistory(from: Date, to: Date, step: Int) throws -> [PowerPoint] {
        let step = max(10, step)
        return try writer.read { db in
            try Row.fetchAll(db, sql: """
                SELECT (ts / ?) * ? AS bucket, AVG(pv_kw) AS pv, AVG(grid_kw) AS grid, AVG(load_kw) AS load,
                       COUNT(*) AS n, AVG(snap_pv_kw) AS snap, CAST(AVG(MAX(0, device_ts - grid_measured_at)) AS INTEGER) AS age
                FROM live_sample WHERE ts >= ? AND ts < ?
                GROUP BY bucket ORDER BY bucket
                """, arguments: [step, step, Self.ts(from), Self.ts(to)]).map { r in
                PowerPoint(ts: r["bucket"], pvKW: r["pv"], gridKW: r["grid"], loadKW: r["load"], samples: r["n"],
                           snapshotPVKW: r["snap"], gridAgeS: r["age"])
            }
        }
    }

    /// Energy per local day, month or year, from the daily table. `from`/`to` are period strings
    /// compared lexically (e.g. "2026-11-01" ..< "2026-12-01"); nil = unbounded.
    public func energy(_ period: EnergyPeriod, from: String? = nil, to: String? = nil) throws -> [EnergyRow] {
        let len = switch period { case .day: 10; case .month: 7; case .year: 4 }
        return try writer.read { db in
            try Row.fetchAll(db, sql: """
                SELECT substr(day, 1, \(len)) AS p, SUM(pv_kwh) AS pv, SUM(imported_kwh) AS imp, SUM(exported_kwh) AS exp
                FROM energy_daily
                WHERE (? IS NULL OR day >= ?) AND (? IS NULL OR day < ?)
                GROUP BY p ORDER BY p
                """, arguments: [from, from, to, to]).map { r in
                let t = EnergyTotals(pvKWh: r["pv"], importedKWh: r["imp"], exportedKWh: r["exp"])
                var row = EnergyRow(period: r["p"], pvKWh: t.pvKWh, importedKWh: t.importedKWh,
                                    exportedKWh: t.exportedKWh, loadKWh: t.loadKWh)
                if period == .day {
                    if let s = try self.daySummary(db, row.period) {
                        row.dataFrom = s.dataFrom; row.dataTo = s.dataTo
                        row.missingMinutes = s.missingMinutes; row.gapMinutes = s.gapMinutes
                    } else if let b = self.dayBounds(row.period) {
                        try self.coverage(db, &row, start: b.0, end: b.1)
                    }
                }
                return row
            }
        }
    }

    /// Local day → [start, end) epoch seconds in the database's time zone.
    public func dayBounds(_ day: String) -> (Int64, Int64)? {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = timeZone; f.dateFormat = "yyyy-MM-dd"
        guard let start = f.date(from: day) else { return nil }
        var cal = Calendar(identifier: .gregorian); cal.timeZone = timeZone
        guard let end = cal.date(byAdding: .day, value: 1, to: start) else { return nil }
        return (Self.ts(start), Self.ts(end))
    }

    func coverage(_ db: Database, _ row: inout EnergyRow, start: Int64, end: Int64) throws {
        guard let r = try Row.fetchOne(db, sql: "SELECT MIN(ts) AS a, MAX(ts) AS b FROM live_sample WHERE ts >= ? AND ts < ?",
                                       arguments: [start, end]),
              let a: Int64 = r["a"], let b: Int64 = r["b"] else {
            row.missingMinutes = Int((end - start) / 60); return
        }
        row.dataFrom = a; row.dataTo = b
        let gaps = try Row.fetchAll(db, sql: "SELECT start_ts, end_ts FROM energy_gap WHERE end_ts > ? AND start_ts < ?",
                                    arguments: [start, end])
        var missing = a - start
        var gapSeconds: Int64 = 0
        for g in gaps {
            let gs: Int64 = g["start_ts"], ge: Int64 = g["end_ts"]
            gapSeconds += min(ge, end) - max(gs, start)
            if gs < start { missing += min(ge, end) - start } // across midnight: not in this day's total
        }
        let now = Self.ts(Date())
        if end <= now { missing += end - b } // finished day: missing tail
        row.missingMinutes = Int(max(0, missing) / 60)
        row.gapMinutes = Int(max(0, gapSeconds) / 60)
    }

    public func energyGaps(from: Date, to: Date) throws -> [EnergyGapRow] {
        try writer.read { db in
            try Row.fetchAll(db, sql: "SELECT * FROM energy_gap WHERE end_ts > ? AND start_ts < ? ORDER BY start_ts",
                             arguments: [Self.ts(from), Self.ts(to)]).map {
                EnergyGapRow(from: $0["start_ts"], to: $0["end_ts"], pvKWh: $0["pv_kwh"],
                             importedKWh: $0["imported_kwh"], exportedKWh: $0["exported_kwh"])
            }
        }
    }

    /// 15-minute energy slots within [from, to), as API rows.
    public func energySlotRows(from: Date, to: Date) throws -> [EnergySlotRow] {
        try energySlots(from: from, to: to).map {
            EnergySlotRow(slot: $0.slot, pvKWh: $0.totals.pvKWh, importedKWh: $0.totals.importedKWh,
                          exportedKWh: $0.totals.exportedKWh, loadKWh: $0.totals.loadKWh)
        }
    }

    /// 15-minute energy slots within [from, to).
    public func energySlots(from: Date, to: Date) throws -> [(slot: Int64, totals: EnergyTotals)] {
        try writer.read { db in
            try Row.fetchAll(db, sql: """
                SELECT * FROM energy_15min WHERE slot >= ? AND slot < ? ORDER BY slot
                """, arguments: [Self.ts(from), Self.ts(to)]).map { r in
                (r["slot"], EnergyTotals(pvKWh: r["pv_kwh"], importedKWh: r["imported_kwh"], exportedKWh: r["exported_kwh"]))
            }
        }
    }

    public func alerts(openOnly: Bool = false, limit: Int = 200) throws -> [AlertRow] {
        try alerts(AlertFilter(openOnly: openOnly, limit: limit))
    }

    public func alerts(_ f: AlertFilter) throws -> [AlertRow] {
        var clauses: [String] = [], args: [DatabaseValueConvertible?] = []
        if f.openOnly { clauses.append("resolved_at IS NULL") }
        if let l = f.level { clauses.append("level = ?"); args.append(l) }
        if let c = f.code { clauses.append("code = ?"); args.append(c) }
        if let from = f.from { clauses.append("COALESCE(resolved_at, 9223372036854775807) >= ?"); args.append(from) }
        if let to = f.to { clauses.append("raised_at < ?"); args.append(to) }
        if let u = f.updatedSince { clauses.append("(resolved_at IS NULL OR updated_at >= ?)"); args.append(u) }
        args.append(f.limit)
        let sql = "SELECT * FROM alert" + (clauses.isEmpty ? "" : " WHERE " + clauses.joined(separator: " AND "))
            + " ORDER BY raised_at DESC, id DESC LIMIT ?"
        return try writer.read { db in
            try Row.fetchAll(db, sql: sql, arguments: StatementArguments(args)).map(Self.alertRow)
        }
    }

    public func alert(id: Int64) throws -> AlertRow? {
        try writer.read { db in try Row.fetchOne(db, sql: "SELECT * FROM alert WHERE id = ?", arguments: [id]).map(Self.alertRow) }
    }

    static func alertRow(_ r: Row) -> AlertRow {
        let json: String = r["params"]
        let params = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: String] ?? [:]
        return AlertRow(id: r["id"], code: r["code"], level: r["level"], deviceSerial: r["device_serial"],
                        params: params, raisedAt: r["raised_at"], resolvedAt: r["resolved_at"],
                        status: r["status"] ?? "active", startedAt: r["started_at"], ackedAt: r["acked_at"],
                        mutedUntil: r["muted_until"], muteKind: r["mute_kind"], clearingSince: r["clearing_since"],
                        parentID: r["parent_id"], updatedAt: r["updated_at"])
    }

    public func count(_ table: String) throws -> Int {
        precondition(table.allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" })
        return try writer.read { db in try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM \(table)") ?? 0 }
    }

    static func liveRow(_ r: Row) -> LiveRow {
        LiveRow(ts: r["ts"], pvKW: r["pv_kw"], gridKW: r["grid_kw"], loadKW: r["load_kw"],
                pvSource: r["pv_source"], gridSource: r["grid_source"], essKW: r["ess_kw"], soc: r["soc"],
                pvLifetimeKWh: r["pv_kwh"], importedLifetimeKWh: r["imported_kwh"],
                exportedLifetimeKWh: r["exported_kwh"], deviceTs: r["device_ts"], latencyMs: r["latency_ms"],
                snapshotPVKW: r["snap_pv_kw"],
                gridAgeS: { () -> Int64? in
                    guard let d: Int64 = r["device_ts"], let g: Int64 = r["grid_measured_at"] else { return nil }
                    return max(0, d - g)
                }())
    }
}
