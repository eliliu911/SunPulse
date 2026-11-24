import Foundation
import GRDB
import SunPulseKit

extension SunPulseDatabase {
    public func roofLayout() throws -> RoofLayout? {
        try writer.read { db in
            guard let json = try String.fetchOne(db, sql: "SELECT json FROM roof_layout WHERE id = 1") else { return nil }
            return try JSONDecoder().decode(RoofLayout.self, from: Data(json.utf8))
        }
    }

    public func setRoofLayout(_ layout: RoofLayout, now: Date = Date()) throws {
        let json = String(decoding: try JSONEncoder().encode(layout), as: UTF8.self)
        try writer.write { db in
            try db.execute(sql: "INSERT OR REPLACE INTO roof_layout (id, json, updated) VALUES (1, ?, ?)",
                           arguments: [json, Int64(now.timeIntervalSince1970)])
        }
    }

    public func panelOrientations() throws -> [PanelOrientation] {
        try writer.read { db in
            try Row.fetchAll(db, sql: "SELECT * FROM panel_orientation ORDER BY serial").map { r in
                PanelOrientation(serial: r["serial"], probabilities: [r["p_south"], r["p_west"], r["p_east"], r["p_north"]],
                                 array: r["array"], slot: r["slot"], confirmed: (r["confirmed"] as Int) != 0)
            }
        }
    }

    /// Writes all rows (one transaction): placements, confirmations and probabilities.
    public func setPanelOrientations(_ rows: [PanelOrientation], source: String? = nil, now: Date = Date()) throws {
        try writer.write { db in
            for o in rows {
                let p = o.probabilities + Array(repeating: 0, count: max(0, 4 - o.probabilities.count))
                try db.execute(sql: """
                    INSERT INTO panel_orientation (serial, p_south, p_west, p_east, p_north, array, slot, confirmed, source, updated)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    ON CONFLICT(serial) DO UPDATE SET p_south = excluded.p_south, p_west = excluded.p_west,
                        p_east = excluded.p_east, p_north = excluded.p_north, array = excluded.array, slot = excluded.slot,
                        confirmed = excluded.confirmed, source = COALESCE(excluded.source, panel_orientation.source),
                        updated = excluded.updated
                    """, arguments: [o.serial, p[0], p[1], p[2], p[3], o.array, o.slot, o.confirmed ? 1 : 0, source,
                                     Int64(now.timeIntervalSince1970)])
            }
        }
    }
}
