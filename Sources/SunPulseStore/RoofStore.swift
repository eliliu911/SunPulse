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

    static func orientation(_ r: Row) -> PanelOrientation {
        PanelOrientation(serial: r["serial"], probabilities: [r["p_south"], r["p_west"], r["p_east"], r["p_north"]],
                         array: r["array"], slot: r["slot"], confirmed: (r["confirmed"] as Int) != 0,
                         slotConfirmed: (r["slot_confirmed"] as Int) != 0, arrayConfirmed: (r["array_confirmed"] as Int) != 0,
                         slotBasis: r["slot_basis"])
    }

    public func panelOrientations() throws -> [PanelOrientation] {
        try writer.read { db in
            try Row.fetchAll(db, sql: "SELECT * FROM panel_orientation ORDER BY serial").map { r in
                Self.orientation(r)
            }
        }
    }

    /// Writes all rows (one transaction): placements, confirmations and probabilities.
    public func setPanelOrientations(_ rows: [PanelOrientation], source: String? = nil, now: Date = Date()) throws {
        try writer.write { db in
            for o in rows {
                let p = o.probabilities + Array(repeating: 0, count: max(0, 4 - o.probabilities.count))
                try db.execute(sql: """
                    INSERT INTO panel_orientation (serial, p_south, p_west, p_east, p_north, array, slot, confirmed, slot_confirmed,
                                                   array_confirmed, slot_basis, source, updated)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    ON CONFLICT(serial) DO UPDATE SET p_south = excluded.p_south, p_west = excluded.p_west,
                        p_east = excluded.p_east, p_north = excluded.p_north, array = excluded.array, slot = excluded.slot,
                        confirmed = excluded.confirmed, slot_confirmed = excluded.slot_confirmed,
                        array_confirmed = excluded.array_confirmed, slot_basis = excluded.slot_basis,
                        source = COALESCE(excluded.source, panel_orientation.source), updated = excluded.updated
                    """, arguments: [o.serial, p[0], p[1], p[2], p[3], o.array, o.slot, o.confirmed ? 1 : 0, o.slotConfirmed ? 1 : 0,
                                     o.arrayConfirmed ? 1 : 0, o.slotBasis, source, Int64(now.timeIntervalSince1970)])
            }
        }
    }

    /// Confirms (or undoes the confirmation of) one panel's slot, in one transaction that touches
    /// only that row: `source` and `updated` record who and when. A confirmed panel joins the panel
    /// group of its array. Returns false (nothing written) when the serial is unknown, the slot is
    /// not in the stored layout, or the row already is in that state.
    @discardableResult
    public func setSlotConfirmed(serial: String, _ on: Bool, source: String, now: Date = Date()) throws -> Bool {
        let ts = Int64(now.timeIntervalSince1970)
        return try writer.write { db in
            guard let r = try Row.fetchOne(db, sql: "SELECT * FROM panel_orientation WHERE serial = ?", arguments: [serial]) else { return false }
            let layout = try String.fetchOne(db, sql: "SELECT json FROM roof_layout WHERE id = 1")
                .flatMap { try? JSONDecoder().decode(RoofLayout.self, from: Data($0.utf8)) }
            guard let o = Self.orientation(r).settingSlotConfirmed(on, layout: layout) else { return false }
            try db.execute(sql: """
                UPDATE panel_orientation SET confirmed = ?, slot_confirmed = ?, array_confirmed = ?, source = ?, updated = ?
                WHERE serial = ?
                """, arguments: [o.confirmed ? 1 : 0, o.slotConfirmed ? 1 : 0, o.arrayConfirmed ? 1 : 0, source, ts, serial])
            if on, let g = try Row.fetchAll(db, sql: "SELECT id, name FROM panel_group ORDER BY position, id")
                .first(where: { Self.groupNamed($0["name"] as String, array: o.array) }) {
                try db.execute(sql: "UPDATE device SET roof = ? WHERE serial = ? AND type = 'inverter'",
                               arguments: [String(g["id"] as Int64), serial])
            }
            try Self.bumpRevision(db, ts: ts)
            return true
        }
    }

    public enum CorrectionOutcome: Equatable, Sendable { case applied, alreadyApplied, refused(String) }

    /// Applies a user-confirmed correction once, in one transaction: moves and confirms the named
    /// panels (by serial), records `source` on their rows, puts each into the panel group of its new
    /// array, and records the correction (setting `roof.correction.<id>`) so later launches leave
    /// the panels where the user may have moved them since. Running it again changes nothing.
    @discardableResult
    public func applyPanelCorrection(_ c: PanelCorrections.Correction, layout: RoofLayout, now: Date = Date()) throws -> CorrectionOutcome {
        let key = "roof.correction.\(c.id)"
        let ts = Int64(now.timeIntervalSince1970)
        return try writer.write { db in
            if try String.fetchOne(db, sql: "SELECT value FROM setting WHERE key = ?", arguments: [key]) != nil { return .alreadyApplied }
            let rows = try Row.fetchAll(db, sql: "SELECT * FROM panel_orientation").map { r in
                Self.orientation(r)
            }
            let out: [PanelOrientation]
            switch c.applied(to: rows, layout: layout) {
            case .success(let r): out = r
            case .failure(let p): return .refused(p.summary)
            }
            let groups = try Row.fetchAll(db, sql: "SELECT id, name FROM panel_group ORDER BY position, id")
            for m in c.panels {
                guard let o = out.first(where: { $0.serial == m.serial }) else { continue }
                let p = o.probabilities + Array(repeating: 0, count: max(0, 4 - o.probabilities.count))
                try db.execute(sql: """
                    UPDATE panel_orientation SET array = ?, slot = ?, confirmed = 1, slot_confirmed = ?, array_confirmed = 1, slot_basis = ?,
                        p_south = ?, p_west = ?, p_east = ?, p_north = ?, source = ?, updated = ? WHERE serial = ?
                    """, arguments: [o.array, o.slot, o.slotConfirmed ? 1 : 0, o.slotBasis, p[0], p[1], p[2], p[3], c.source, ts, o.serial])
                if let g = groups.first(where: { Self.groupNamed($0["name"] as String, array: o.array) }) {
                    try db.execute(sql: "UPDATE device SET roof = ? WHERE serial = ? AND type = 'inverter'",
                                   arguments: [String(g["id"] as Int64), o.serial])
                }
            }
            try db.execute(sql: "INSERT INTO setting (key, value, updated_at) VALUES (?, ?, ?)",
                           arguments: [key, c.source, ts])
            try Self.bumpRevision(db, ts: ts)
            return .applied
        }
    }

    /// A panel group belongs to an array when its name is the array id, or starts with it followed
    /// by something that is not a letter or digit ("AR-01 南"), so "AR-1" never matches "AR-10".
    static func groupNamed(_ name: String, array: String) -> Bool {
        guard !array.isEmpty, name.hasPrefix(array) else { return false }
        guard let next = name.dropFirst(array.count).unicodeScalars.first else { return true }
        return !CharacterSet.alphanumerics.contains(next)
    }
}
