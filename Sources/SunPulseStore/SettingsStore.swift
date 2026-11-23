import Foundation
import GRDB
import SunPulseKit

/// A user-defined panel group (device.roof holds its id as text).
public struct PanelGroup: Codable, Equatable, Sendable, Identifiable {
    public var id: Int64
    public var name: String
    public var orientation: String?
    public var position: Int
    public init(id: Int64, name: String, orientation: String? = nil, position: Int = 0) {
        self.id = id; self.name = name; self.orientation = orientation; self.position = position
    }
}

/// Settings table: the single source of truth for site configuration, shared by sunpulsed and the
/// app (both open the same database). Values are text; `SiteSettings` gives them types.
extension SunPulseDatabase {
    public func settings() throws -> [String: String] {
        try writer.read { db in
            Dictionary(uniqueKeysWithValues: try Row.fetchAll(db, sql: "SELECT key, value FROM setting").map {
                (String($0["key"]), String($0["value"]))
            })
        }
    }

    /// nil value = remove the key (back to the neutral default).
    public func setSettings(_ changes: [String: String?], at time: Date = Date()) throws {
        let ts = Self.ts(time)
        try writer.write { db in
            for (key, value) in changes {
                if let value {
                    try db.execute(sql: """
                        INSERT INTO setting (key, value, updated_at) VALUES (?, ?, ?)
                        ON CONFLICT(key) DO UPDATE SET value = excluded.value, updated_at = excluded.updated_at
                        WHERE value != excluded.value
                        """, arguments: [key, value, ts])
                } else {
                    try db.execute(sql: "DELETE FROM setting WHERE key = ?", arguments: [key])
                }
            }
            try db.execute(sql: """
                INSERT INTO setting (key, value, updated_at) VALUES ('_revision', '1', ?)
                ON CONFLICT(key) DO UPDATE SET value = CAST(value AS INTEGER) + 1, updated_at = excluded.updated_at
                """, arguments: [ts])
        }
    }

    /// Bumped on every change; sunpulsed polls it to reload without a restart.
    public func settingsRevision() throws -> Int64 {
        try writer.read { db in try Int64.fetchOne(db, sql: "SELECT CAST(value AS INTEGER) FROM setting WHERE key = '_revision'") ?? 0 }
    }

    // MARK: Panel groups

    public func panelGroups() throws -> [PanelGroup] {
        try writer.read { db in
            try Row.fetchAll(db, sql: "SELECT * FROM panel_group ORDER BY position, id").map {
                PanelGroup(id: $0["id"], name: $0["name"], orientation: $0["orientation"], position: $0["position"])
            }
        }
    }

    @discardableResult
    public func addPanelGroup(name: String, orientation: String? = nil) throws -> PanelGroup {
        try writer.write { db in
            let pos = try Int.fetchOne(db, sql: "SELECT COALESCE(MAX(position), -1) + 1 FROM panel_group") ?? 0
            try db.execute(sql: "INSERT INTO panel_group (name, orientation, position) VALUES (?, ?, ?)",
                           arguments: [name, orientation, pos])
            return PanelGroup(id: db.lastInsertedRowID, name: name, orientation: orientation, position: pos)
        }
    }

    public func updatePanelGroup(_ g: PanelGroup) throws {
        try writer.write { db in
            try db.execute(sql: "UPDATE panel_group SET name = ?, orientation = ?, position = ? WHERE id = ?",
                           arguments: [g.name, g.orientation, g.position, g.id])
        }
    }

    /// Deleting a group leaves its panels unassigned (shown under "all panels").
    public func deletePanelGroup(id: Int64) throws {
        try writer.write { db in
            try db.execute(sql: "UPDATE device SET roof = NULL WHERE roof = ?", arguments: [String(id)])
            try db.execute(sql: "DELETE FROM panel_group WHERE id = ?", arguments: [id])
        }
    }

    /// nil group = unassigned.
    public func assignPanels(_ serials: [String], to group: Int64?) throws {
        try writer.write { db in
            for s in serials {
                try db.execute(sql: "UPDATE device SET roof = ? WHERE serial = ? AND type = 'inverter'",
                               arguments: [group.map(String.init), s])
            }
        }
    }

    /// One-time split migrated from the old two-roof layout ("groups.pendingSplit" = first count or
    /// "half"): applied once panels exist and none is assigned yet, then the key is removed.
    @discardableResult
    public func applyPendingGroupSplit() throws -> Bool {
        let settings = try settings()
        guard let pending = settings[SiteSettings.Key.pendingGroupSplit] else { return false }
        let groups = try panelGroups()
        guard groups.count >= 2 else { try setSettings([SiteSettings.Key.pendingGroupSplit: nil]); return false }
        let serials = try writer.read { db in
            try String.fetchAll(db, sql: "SELECT serial FROM device WHERE type = 'inverter' ORDER BY serial")
        }
        guard !serials.isEmpty else { return false }
        let assigned = try writer.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM device WHERE type = 'inverter' AND roof IS NOT NULL") ?? 0
        }
        if assigned == 0 {
            let first = Int(pending).map { min(max($0, 0), serials.count) } ?? (serials.count + 1) / 2
            try assignPanels(Array(serials.prefix(first)), to: groups[0].id)
            try assignPanels(Array(serials.dropFirst(first)), to: groups[1].id)
        }
        try setSettings([SiteSettings.Key.pendingGroupSplit: nil])
        return true
    }

    /// Highest site PV seen (kW) since `since`; basis of the rated-power estimate when none is set.
    public func maxPVKW(since: Date) throws -> Double? {
        try writer.read { db in
            try Double.fetchOne(db, sql: "SELECT MAX(pv_kw) FROM live_sample WHERE ts >= ?", arguments: [Self.ts(since)])
        }
    }
}
