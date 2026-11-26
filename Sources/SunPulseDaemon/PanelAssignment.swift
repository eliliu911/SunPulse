import Foundation
import SunPulseKit
import SunPulseStore

/// /panels/assignment: which array each panel most likely belongs to, from the newest full clear
/// day of inverter reports. A suggestion only — the app shows it and the user confirms.
public struct AssignmentReport: Codable, Sendable, Equatable {
    /// ready | needsFullDay | notClear | noGeometry | noData
    public var status: String
    /// Local day used (YYYY-MM-DD).
    public var day: String?
    public var clearness: Double?
    /// The location was estimated from the time zone.
    public var locationEstimated: Bool
    public var arrays: [ArrayModel.ArrayResult]
    public var panels: [ArrayModel.PanelResult]
    /// Without array geometry: morning / noon / afternoon clusters instead.
    public var clusters: [OrientationSuggest.Suggestion]
}

public enum PanelAssignment {
    /// Days searched for a clear day: exactly what raw inverter samples are kept for, so a longer
    /// look-back can never silently search days whose samples are gone.
    public static let lookbackDays = Int(SunPulseDatabase.Retention().raw / 86_400)

    public static func report(db: SunPulseDatabase, config: DaemonConfig, now: Date, days: Int = lookbackDays) throws -> AssignmentReport {
        let loc = config.location
        let tz = config.resolvedTimeZone
        let groups = try db.panelGroups()
        let arrays = groups.compactMap { g -> ArrayModel.Array? in
            guard let az = g.azimuth, let n = g.expectedCount, n > 0 else { return nil }
            let offset = config.roofAzimuthOffset
            return ArrayModel.Array(id: g.id, name: g.name, azimuth: az + offset, alternateAzimuth: g.alternateAzimuth.map { $0 + offset },
                                    tilt: g.tilt ?? 20, count: n)
        }
        var cal = Calendar(identifier: .gregorian); cal.timeZone = tz
        var status = "noData"
        var anyFull = false
        let fmt = DateFormatter(); fmt.calendar = cal; fmt.timeZone = tz; fmt.dateFormat = "yyyy-MM-dd"
        fmt.locale = Locale(identifier: "en_US_POSIX")

        for back in 0..<days {
            guard let dayStart = cal.date(byAdding: .day, value: -back, to: cal.startOfDay(for: now)),
                  let dayEnd = cal.date(byAdding: .day, value: 1, to: dayStart) else { continue }
            let byTime = try db.inverterSamples(from: dayStart, to: min(dayEnd, now))
            guard let first = byTime.keys.min(), let last = byTime.keys.max() else { continue }
            if status == "noData" { status = "needsFullDay" }
            let solar = SolarClock.day(for: dayStart.addingTimeInterval(43_200), latitude: loc.latitude,
                                       longitude: loc.longitude, timeZone: tz)
            guard let rise = solar.sunrise, let set = solar.sunset,
                  ArrayModel.coversDay(first: first, last: last, sunrise: rise, sunset: set) else { continue }
            anyFull = true
            var samples: [String: [Date: Double]] = [:]
            for (t, row) in byTime { for (s, kw) in row { samples[s, default: [:]][t] = kw } }

            guard !arrays.isEmpty else {
                // No geometry: cluster by morning vs afternoon energy around solar noon.
                let noon = solar.solarNoon
                let days = samples.map { s, pts -> OrientationSuggest.PanelDay in
                    let sorted = pts.sorted { $0.key < $1.key }
                    var am = 0.0, pm = 0.0
                    for (i, p) in sorted.enumerated() where i > 0 {
                        let dt = p.key.timeIntervalSince(sorted[i - 1].key) / 3600
                        guard dt < 0.5 else { continue }
                        let e = (p.value + sorted[i - 1].value) / 2 * dt
                        if p.key <= noon { am += e } else { pm += e }
                    }
                    return OrientationSuggest.PanelDay(serial: s, amKWh: am, pmKWh: pm)
                }
                return AssignmentReport(status: "noGeometry", day: fmt.string(from: dayStart), clearness: nil,
                                        locationEstimated: loc.estimated, arrays: [], panels: [],
                                        clusters: OrientationSuggest.suggest(days))
            }
            guard let r = ArrayModel.assign(samples: samples, times: Array(byTime.keys), arrays: arrays,
                                            latitude: loc.latitude, longitude: loc.longitude) else { continue }
            if r.clearness >= ArrayModel.clearThreshold {
                return AssignmentReport(status: "ready", day: fmt.string(from: dayStart), clearness: r.clearness,
                                        locationEstimated: loc.estimated, arrays: r.arrays, panels: r.panels, clusters: [])
            }
            status = "notClear"
        }
        if arrays.isEmpty && status != "noData" && !anyFull { status = "needsFullDay" }
        return AssignmentReport(status: anyFull ? status : (status == "noData" ? "noData" : "needsFullDay"), day: nil,
                                clearness: nil, locationEstimated: loc.estimated, arrays: [], panels: [], clusters: [])
    }
}
