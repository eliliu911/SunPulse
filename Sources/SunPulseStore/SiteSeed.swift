import Foundation
import GRDB
import SunPulseKit

/// Site facts handed to SunPulse as a file (for example read off the installation drawings):
/// `site-seed.json` next to the database. Imported once per `id` into the settings table and the
/// panel groups; nothing site-specific lives in code. Settings the user already set win, and the
/// groups are only created when the user has none.
public struct SiteSeed: Codable, Sendable, Equatable {
    public static let fileName = "site-seed.json"

    public struct Group: Codable, Sendable, Equatable {
        public var name: String
        public var azimuth: Double?
        public var alternateAzimuth: Double?
        public var tilt: Double?
        public var expectedCount: Int?
        public init(name: String, azimuth: Double? = nil, alternateAzimuth: Double? = nil, tilt: Double? = nil, expectedCount: Int? = nil) {
            self.name = name; self.azimuth = azimuth; self.alternateAzimuth = alternateAzimuth
            self.tilt = tilt; self.expectedCount = expectedCount
        }
    }

    public var id: String
    public var settings: [String: String]
    public var groups: [Group]?
    /// Values the user confirmed (e.g. measured on satellite imagery): applied even over a value
    /// already set, once per seed `id` like the rest.
    public var overrides: [String: String]?

    public init(id: String, settings: [String: String], groups: [Group]? = nil, overrides: [String: String]? = nil) {
        self.id = id; self.settings = settings; self.groups = groups; self.overrides = overrides
    }
}

extension SunPulseDatabase {
    /// Returns true when the seed was applied (now), false when absent or already imported.
    @discardableResult
    public func importSiteSeed(from url: URL) throws -> Bool {
        guard let data = try? Data(contentsOf: url) else { return false }
        let seed = try JSONDecoder().decode(SiteSeed.self, from: data)
        return try importSiteSeed(seed)
    }

    /// One write transaction: the check that this seed is new, the groups and the settings, so the
    /// app and sunpulsed starting together cannot both import it (and create the groups twice).
    @discardableResult
    public func importSiteSeed(_ seed: SiteSeed) throws -> Bool {
        let ts = Self.ts(Date())
        return try writer.write { db in
            var values: [String: String] = [:]
            for r in try Row.fetchAll(db, sql: "SELECT key, value FROM setting") { values[r["key"]] = r["value"] }
            let current = SiteSettings(values)
            guard current[SiteSettings.Key.importedSeed] != seed.id else { return false }
            var changes: [String: String?] = [SiteSettings.Key.importedSeed: seed.id]
            // Secrets never come from a seed.
            for (k, v) in seed.settings where current[k] == nil && !k.hasPrefix("secret.") && !v.isEmpty {
                changes[k] = v
            }
            for (k, v) in seed.overrides ?? [:] where !k.hasPrefix("secret.") && !v.isEmpty { changes[k] = v }
            let haveGroups = (try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM panel_group") ?? 0) > 0
            if let groups = seed.groups, !groups.isEmpty, !haveGroups {
                for g in groups {
                    _ = try Self.insertPanelGroup(db, name: g.name, orientation: g.azimuth.map(PanelGroup.compass), azimuth: g.azimuth,
                                                  alternateAzimuth: g.alternateAzimuth, tilt: g.tilt, expectedCount: g.expectedCount)
                }
            }
            try Self.applySettings(db, changes, ts: ts)
            return true
        }
    }
}
