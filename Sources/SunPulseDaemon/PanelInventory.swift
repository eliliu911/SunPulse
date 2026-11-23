import Foundation
import SunPulseKit
import SunPulseStore

/// The panel list with a status for each panel, shared by the collector (alerts) and the API.
public enum PanelInventory {
    public static func rows(db: SunPulseDatabase, config: DaemonConfig, now: Date) throws -> [InverterRow] {
        var rows = try db.latestInverters(now: now)
        let window = config.panelAlertMinutes * 60
        let sitePV = try db.latestLive().map(\.pvKW)
        let daytimeSince = try db.daytimeSince(thresholdKW: config.daylightRatedKW * PanelAnalysis.daytimeShare)
        let fresh = rows.filter { now.timeIntervalSince1970 - Double($0.ts) < window }
        let median = PanelAnalysis.median(fresh.map(\.acKW))
        let sunUp = config.latitude.flatMap { lat in
            config.longitude.map { SolarClock.isUp(at: now, latitude: lat, longitude: $0) }
        }
        for i in rows.indices {
            let r = rows[i]
            let lastReport = Date(timeIntervalSince1970: TimeInterval(r.ts))
            rows[i].status = PanelAnalysis.state(lastReport: lastReport, kW: r.acKW, now: now, sitePVKW: sitePV,
                                                 ratedKW: config.daylightRatedKW, daytimeSince: daytimeSince, median: median,
                                                 lowPercent: config.panelLowPercent, silentAfter: window,
                                                 sunUp: sunUp).rawValue
            // Power is only meaningful while the panel is reporting.
            if rows[i].status == PanelState.sleeping.rawValue || rows[i].status == PanelState.offline.rawValue {
                rows[i].acKW = 0
            }
        }
        return rows
    }

    /// Median of the panels currently reporting.
    static func median(_ rows: [InverterRow]) -> Double? {
        PanelAnalysis.median(rows.filter { $0.status == "producing" || $0.status == "low" }.map(\.acKW))
    }
}
