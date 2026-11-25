import Foundation
import GRDB
import SunPulseKit

/// History query of the alerts page (all optional; times in epoch seconds).
public struct AlertFilter: Sendable, Equatable {
    public var openOnly = false
    public var level: String?
    public var code: String?
    /// Alerts that were open at some point in [from, to).
    public var from: Int64?
    public var to: Int64?
    /// Open alerts plus those changed since (the app's incremental refresh).
    public var updatedSince: Int64?
    public var limit = 200
    public init(openOnly: Bool = false, level: String? = nil, code: String? = nil, from: Int64? = nil, to: Int64? = nil,
                updatedSince: Int64? = nil, limit: Int = 200) {
        self.openOnly = openOnly; self.level = level; self.code = code; self.from = from; self.to = to
        self.updatedSince = updatedSince; self.limit = limit
    }
}

extension SunPulseDatabase {
    /// Unresolved alerts as the engine sees them.
    public func openAlertStates() throws -> [AlertEngine.Open] {
        try alerts(AlertFilter(openOnly: true, limit: 10_000)).map { r in
            AlertEngine.Open(id: r.id, key: AlertKey(r.code, r.deviceSerial), level: AlertEvent.Level(rawValue: r.level) ?? .info,
                             status: AlertStatus(rawValue: r.status) ?? .active, params: r.params,
                             startedAt: Date(timeIntervalSince1970: TimeInterval(r.startedAt ?? r.raisedAt)),
                             clearingSince: r.clearingSince.map { Date(timeIntervalSince1970: TimeInterval($0)) },
                             parentID: r.parentID)
        }
    }

    /// Applies the engine's actions in one transaction. Returns the ids of alerts opened.
    @discardableResult
    public func apply(_ actions: [AlertEngine.Action], now: Date) throws -> [Int64] {
        guard !actions.isEmpty else { return [] }
        let t = Self.ts(now)
        func json(_ p: [String: String]) throws -> String {
            String(decoding: try JSONSerialization.data(withJSONObject: p, options: [.sortedKeys]), as: UTF8.self)
        }
        return try writer.write { db in
            var opened: [Int64] = []
            var newParent: Int64?
            for a in actions {
                switch a {
                case let .open(key, level, status, params, startedAt, requestedParent):
                    let parentID = requestedParent == AlertEngine.newParent ? newParent : requestedParent
                    try db.execute(sql: """
                        INSERT INTO alert (code, level, device_serial, params, raised_at, started_at, status, parent_id, updated_at)
                        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
                        """, arguments: [key.code, level.rawValue, key.device, try json(params), t, Self.ts(startedAt),
                                         status.rawValue, parentID, t])
                    opened.append(db.lastInsertedRowID)
                    if key.code == AlertRule.ID.gatewayOffline.rawValue { newParent = db.lastInsertedRowID }
                case let .escalate(id, level, status):
                    try db.execute(sql: """
                        UPDATE alert SET level = ?, status = ?, acked_at = NULL, updated_at = ? WHERE id = ? AND resolved_at IS NULL
                        """, arguments: [level.rawValue, status.rawValue, t, id])
                case let .update(id, params):
                    try db.execute(sql: "UPDATE alert SET params = ? WHERE id = ?", arguments: [try json(params), id])
                case let .startClearing(id, at):
                    try db.execute(sql: "UPDATE alert SET clearing_since = ?, updated_at = ? WHERE id = ?",
                                   arguments: [Self.ts(at), t, id])
                case let .cancelClearing(id):
                    try db.execute(sql: "UPDATE alert SET clearing_since = NULL, updated_at = ? WHERE id = ?", arguments: [t, id])
                case let .resolve(id, at):
                    try db.execute(sql: """
                        UPDATE alert SET resolved_at = ?, status = 'resolved', clearing_since = NULL, updated_at = ?
                        WHERE id = ? AND resolved_at IS NULL
                        """, arguments: [Self.ts(at), t, id])
                case let .attach(id, requestedParent):
                    let parentID = requestedParent == AlertEngine.newParent ? newParent : requestedParent
                    try db.execute(sql: "UPDATE alert SET parent_id = ?, updated_at = ? WHERE id = ?", arguments: [parentID, t, id])
                }
            }
            return opened
        }
    }

    /// Acknowledge: the menu bar stops flashing and critical reminders stop. False if not open.
    @discardableResult
    public func acknowledgeAlert(id: Int64, at now: Date) throws -> Bool {
        try writer.write { db in
            try db.execute(sql: """
                UPDATE alert SET status = 'acknowledged', acked_at = ?1, updated_at = ?1
                WHERE id = ?2 AND resolved_at IS NULL
                """, arguments: [Self.ts(now), id])
            return db.changesCount > 0
        }
    }

    /// Mute reminders (the alert is still recorded and shown). `until` nil = until it resolves.
    @discardableResult
    public func muteAlert(id: Int64, kind: AlertMute, until: Date?, at now: Date) throws -> Bool {
        try writer.write { db in
            try db.execute(sql: """
                UPDATE alert SET muted_until = ?, mute_kind = ?, updated_at = ? WHERE id = ? AND resolved_at IS NULL
                """, arguments: [until.map(Self.ts), kind.rawValue, Self.ts(now), id])
            return db.changesCount > 0
        }
    }

    @discardableResult
    public func unmuteAlert(id: Int64, at now: Date) throws -> Bool {
        try writer.write { db in
            try db.execute(sql: "UPDATE alert SET muted_until = NULL, mute_kind = NULL, updated_at = ? WHERE id = ?",
                           arguments: [Self.ts(now), id])
            return db.changesCount > 0
        }
    }
}

extension SunPulseDatabase {
    /// Gateway uptimes (seconds) since `since`, oldest first: a drop between two samples is a reboot.
    public func gatewayUptimes(since: Date) throws -> [Double] {
        try writer.read { db in
            try Double.fetchAll(db, sql: "SELECT uptime_s FROM gateway_sample WHERE ts >= ? AND uptime_s IS NOT NULL ORDER BY ts",
                                arguments: [Self.ts(since)])
        }
    }

    /// Uptime resets in a series of samples.
    public static func reboots(_ uptimes: [Double]) -> Int {
        zip(uptimes, uptimes.dropFirst()).filter { $1 + 60 < $0 }.count
    }

    /// (time, uptime) samples since `since`, oldest first.
    public func gatewayUptimeSamples(since: Date) throws -> [(ts: Int64, uptime: Double)] {
        try writer.read { db in
            try Row.fetchAll(db, sql: "SELECT ts, uptime_s FROM gateway_sample WHERE ts >= ? AND uptime_s IS NOT NULL ORDER BY ts",
                             arguments: [Self.ts(since)]).map { (ts: $0["ts"], uptime: $0["uptime_s"]) }
        }
    }

    /// Reboots between timed samples: uptime grows with the clock, so a restart shows as an uptime
    /// shorter than the previous one plus the time since it (2 minutes' tolerance). Unlike plain
    /// drops this also sees a restart when samples are an hour apart.
    public static func reboots(_ samples: [(ts: Int64, uptime: Double)]) -> Int {
        zip(samples, samples.dropFirst()).filter { a, b in b.uptime + 120 < a.uptime + Double(b.ts - a.ts) }.count
    }
}
