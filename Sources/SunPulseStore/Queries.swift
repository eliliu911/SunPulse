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
}

public struct PowerPoint: Codable, Sendable, Equatable {
    public var ts: Int64
    public var pvKW: Double
    public var gridKW: Double?
    public var loadKW: Double?
    public var samples: Int
}

public struct EnergyRow: Codable, Sendable, Equatable {
    /// `YYYY-MM-DD`, `YYYY-MM` or `YYYY` in the database's time zone.
    public var period: String
    public var pvKWh: Double
    public var importedKWh: Double
    public var exportedKWh: Double
    public var loadKWh: Double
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

    /// Newest sample of every inverter.
    public func latestInverters() throws -> [InverterRow] {
        try writer.read { db in
            try Row.fetchAll(db, sql: """
                SELECT i.*, d.model FROM inverter_sample i
                JOIN (SELECT serial, MAX(ts) AS ts FROM inverter_sample GROUP BY serial) l
                  ON l.serial = i.serial AND l.ts = i.ts
                LEFT JOIN device d ON d.serial = i.serial
                ORDER BY i.serial
                """).map { r in
                InverterRow(ts: r["ts"], serial: r["serial"], model: r["model"], measuredAt: r["measured_at"],
                            acKW: r["ac_kw"], acVolts: r["ac_v"], acAmps: r["ac_a"], frequencyHz: r["hz"],
                            heatsinkC: r["heatsink_c"], dcVolts: r["dc_v"], dcAmps: r["dc_a"], dcKW: r["dc_kw"],
                            lifetimeKWh: r["lifetime_kwh"])
            }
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
                       COUNT(*) AS n
                FROM live_sample WHERE ts >= ? AND ts < ?
                GROUP BY bucket ORDER BY bucket
                """, arguments: [step, step, Self.ts(from), Self.ts(to)]).map { r in
                PowerPoint(ts: r["bucket"], pvKW: r["pv"], gridKW: r["grid"], loadKW: r["load"], samples: r["n"])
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
                return EnergyRow(period: r["p"], pvKWh: t.pvKWh, importedKWh: t.importedKWh,
                                 exportedKWh: t.exportedKWh, loadKWh: t.loadKWh)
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
        try writer.read { db in
            try Row.fetchAll(db, sql: """
                SELECT * FROM alert \(openOnly ? "WHERE resolved_at IS NULL" : "")
                ORDER BY raised_at DESC, id DESC LIMIT ?
                """, arguments: [limit]).map { r in
                let json: String = r["params"]
                let params = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: String] ?? [:]
                return AlertRow(id: r["id"], code: r["code"], level: r["level"], deviceSerial: r["device_serial"],
                                params: params, raisedAt: r["raised_at"], resolvedAt: r["resolved_at"])
            }
        }
    }

    public func count(_ table: String) throws -> Int {
        precondition(table.allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" })
        return try writer.read { db in try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM \(table)") ?? 0 }
    }

    static func liveRow(_ r: Row) -> LiveRow {
        LiveRow(ts: r["ts"], pvKW: r["pv_kw"], gridKW: r["grid_kw"], loadKW: r["load_kw"],
                pvSource: r["pv_source"], gridSource: r["grid_source"], essKW: r["ess_kw"], soc: r["soc"],
                pvLifetimeKWh: r["pv_kwh"], importedLifetimeKWh: r["imported_kwh"],
                exportedLifetimeKWh: r["exported_kwh"])
    }
}
