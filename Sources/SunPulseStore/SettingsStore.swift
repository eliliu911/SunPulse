import Foundation
import GRDB
import SunPulseKit

/// A user-defined panel group (device.roof holds its id as text).
public struct PanelGroup: Codable, Equatable, Sendable, Identifiable {
    public var id: Int64
    public var name: String
    public var orientation: String?
    public var position: Int
    /// Array geometry (from the installation drawings): degrees clockwise from north, tilt, panels.
    public var azimuth: Double?
    /// The array may face this way instead (the assignment solver tests both).
    public var alternateAzimuth: Double?
    public var tilt: Double?
    public var expectedCount: Int?
    public init(id: Int64, name: String, orientation: String? = nil, position: Int = 0, azimuth: Double? = nil,
                alternateAzimuth: Double? = nil, tilt: Double? = nil, expectedCount: Int? = nil) {
        self.id = id; self.name = name; self.orientation = orientation; self.position = position
        self.azimuth = azimuth; self.alternateAzimuth = alternateAzimuth; self.tilt = tilt; self.expectedCount = expectedCount
    }

    /// Compass letter for an azimuth: N / NE / E / … (45° sectors).
    public static func compass(_ azimuth: Double) -> String {
        let names = ["N", "NE", "E", "SE", "S", "SW", "W", "NW"]
        let a = (azimuth.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)
        return names[Int((a + 22.5) / 45) % 8]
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

    /// nil value = remove the key (back to the neutral default). `_revision` is bumped only when a
    /// value actually changed, so sunpulsed does not reload for a no-op write.
    public func setSettings(_ changes: [String: String?], at time: Date = Date()) throws {
        let ts = Self.ts(time)
        try writer.write { db in try Self.applySettings(db, changes, ts: ts) }
    }

    static func applySettings(_ db: Database, _ changes: [String: String?], ts: Int64) throws {
        let before = db.totalChangesCount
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
        guard db.totalChangesCount != before else { return }
        try bumpRevision(db, ts: ts)
    }

    static func bumpRevision(_ db: Database, ts: Int64) throws {
        try db.execute(sql: """
            INSERT INTO setting (key, value, updated_at) VALUES ('_revision', '1', ?)
            ON CONFLICT(key) DO UPDATE SET value = CAST(value AS INTEGER) + 1, updated_at = excluded.updated_at
            """, arguments: [ts])
    }

    /// Revision and values from one read transaction, so the values always belong to that revision
    /// (two separate reads could pair a newer value set with an older revision, or the reverse).
    public func settingsSnapshot() throws -> (revision: Int64, values: [String: String]) {
        try writer.read { db in
            var values: [String: String] = [:]
            for r in try Row.fetchAll(db, sql: "SELECT key, value FROM setting") { values[r["key"]] = r["value"] }
            return (Int64(values["_revision"] ?? "") ?? 0, values)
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
                PanelGroup(id: $0["id"], name: $0["name"], orientation: $0["orientation"], position: $0["position"],
                           azimuth: $0["azimuth"], alternateAzimuth: $0["alt_azimuth"], tilt: $0["tilt"],
                           expectedCount: $0["expected_count"])
            }
        }
    }

    @discardableResult
    public func addPanelGroup(name: String, orientation: String? = nil, azimuth: Double? = nil,
                              alternateAzimuth: Double? = nil, tilt: Double? = nil, expectedCount: Int? = nil) throws -> PanelGroup {
        try writer.write { db in
            try Self.insertPanelGroup(db, name: name, orientation: orientation, azimuth: azimuth,
                                      alternateAzimuth: alternateAzimuth, tilt: tilt, expectedCount: expectedCount)
        }
    }

    static func insertPanelGroup(_ db: Database, name: String, orientation: String?, azimuth: Double?,
                                 alternateAzimuth: Double?, tilt: Double?, expectedCount: Int?) throws -> PanelGroup {
        do {
            let pos = try Int.fetchOne(db, sql: "SELECT COALESCE(MAX(position), -1) + 1 FROM panel_group") ?? 0
            try db.execute(sql: """
                INSERT INTO panel_group (name, orientation, position, azimuth, alt_azimuth, tilt, expected_count)
                VALUES (?, ?, ?, ?, ?, ?, ?)
                """, arguments: [name, orientation, pos, azimuth, alternateAzimuth, tilt, expectedCount])
            return PanelGroup(id: db.lastInsertedRowID, name: name, orientation: orientation, position: pos, azimuth: azimuth,
                              alternateAzimuth: alternateAzimuth, tilt: tilt, expectedCount: expectedCount)
        }
    }

    public func updatePanelGroup(_ g: PanelGroup) throws {
        try writer.write { db in
            try db.execute(sql: """
                UPDATE panel_group SET name = ?, orientation = ?, position = ?, azimuth = ?, alt_azimuth = ?, tilt = ?,
                    expected_count = ? WHERE id = ?
                """, arguments: [g.name, g.orientation, g.position, g.azimuth, g.alternateAzimuth, g.tilt, g.expectedCount, g.id])
        }
    }

    /// Group of every panel (serial → group id; nil = unassigned).
    public func panelAssignments() throws -> [String: Int64?] {
        try writer.read { db in
            var out: [String: Int64?] = [:]
            for r in try Row.fetchAll(db, sql: "SELECT serial, roof FROM device WHERE type = 'inverter'") {
                out[r["serial"]] = .some((r["roof"] as String?).flatMap { Int64($0) })
            }
            return out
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

    /// Highest site PV seen (kW) since `since`; basis of the rated-power estimate when none is set.
    public func maxPVKW(since: Date) throws -> Double? {
        try writer.read { db in
            // Live samples are kept 30 days; older peaks come from the daily summaries.
            try Double.fetchOne(db, sql: """
                SELECT MAX(kw) FROM (SELECT MAX(pv_kw) AS kw FROM live_sample WHERE ts >= ?1
                                     UNION ALL SELECT MAX(peak_pv_kw) FROM day_summary WHERE peak_ts >= ?1)
                """, arguments: [Self.ts(since)])
        }
    }
}
