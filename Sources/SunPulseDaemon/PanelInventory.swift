import Foundation
import SunPulseKit
import SunPulseStore

/// The panel list with a status for each panel, shared by the collector (alerts) and the API.
public enum PanelInventory {
    /// Rows with status, plus the peer median each panel was compared against (serial → kW) and the
    /// comparison keys (serial → facing or group).
    /// `keys`: the panels' facings, if the caller has read them already (or could not read them).
    public static func evaluate(db: SunPulseDatabase, config: DaemonConfig, now: Date, keys known: [String: String]? = nil)
        throws -> (rows: [InverterRow], peers: [String: Double], judged: Bool, keys: [String: String]) {
        var rows = try db.latestInverters(now: now)
        let window = config.panelAlertMinutes * 60
        let sitePV = try db.latestLive().map(\.pvKW)
        let daytimeSince = try db.daytimeSince(thresholdKW: config.daylightRatedKW * PanelAnalysis.daytimeShare)
        let fresh = rows.filter { now.timeIntervalSince1970 - Double($0.ts) < window }
        let loc = config.location
        let elevation = SolarClock.elevation(at: now, latitude: loc.latitude, longitude: loc.longitude)
        let sunUp = elevation > SolarClock.horizon
        // Low-output judgements only with a high sun and a working array; compared within the same
        // orientation once panels are assigned to arrays with an azimuth.
        let arrayKW = fresh.isEmpty ? sitePV : fresh.reduce(0) { $0 + $1.acKW }
        let judged = PanelAnalysis.lowJudgementAllowed(sunElevation: elevation, arrayKW: arrayKW, ratedKW: config.daylightRatedKW)
        let keys = try known ?? orientationKeys(db: db)
        let peers = PanelAnalysis.peerMedians(fresh.map { ($0.serial, keys[$0.serial], $0.acKW) })
        for i in rows.indices {
            let r = rows[i]
            let lastReport = Date(timeIntervalSince1970: TimeInterval(r.ts))
            var state = PanelAnalysis.state(lastReport: lastReport, kW: r.acKW, now: now, sitePVKW: sitePV,
                                            ratedKW: config.daylightRatedKW, daytimeSince: daytimeSince,
                                            median: peers[r.serial], lowPercent: config.panelLowPercent,
                                            silentAfter: window, sunUp: sunUp)
            if state == .low && !judged { state = .producing }
            rows[i].status = state.rawValue
            // Power is only meaningful while the panel is reporting.
            if state == .sleeping || state == .offline { rows[i].acKW = 0 }
        }
        return (rows, peers, judged, keys)
    }

    public static func rows(db: SunPulseDatabase, config: DaemonConfig, now: Date) throws -> [InverterRow] {
        try evaluate(db: db, config: config, now: now).rows
    }

    /// serial → comparison key: the facing of the panel's array in the roof layout (south / west /
    /// east / north; arrays facing the same way compare together). Panels not placed on the layout
    /// fall back to their group's azimuth, else the group, else nil.
    static func orientationKeys(db: SunPulseDatabase) throws -> [String: String] {
        let groups = Dictionary(uniqueKeysWithValues: try db.panelGroups().map { ($0.id, $0) })
        var out: [String: String] = [:]
        for (serial, gid) in try db.panelAssignments() {
            guard let gid, let g = groups[gid] else { continue }
            out[serial] = g.azimuth.flatMap { PanelOrientation.Facing(azimuth: $0) }.map { "f\($0.rawValue)" } ?? "g\(gid)"
        }
        if let layout = try db.roofLayout() {
            let facing = Dictionary(layout.arrays.compactMap { a in PanelOrientation.Facing(azimuth: a.azimuth).map { (a.group, $0) } },
                                    uniquingKeysWith: { a, _ in a })
            for o in try db.panelOrientations() { if let f = facing[o.array] { out[o.serial] = "f\(f.rawValue)" } }
        }
        return out
    }
}
