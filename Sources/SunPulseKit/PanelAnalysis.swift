import Foundation

/// Shared panel statistics for the collector (alerts) and the app (status colours, inspector).
public enum PanelAnalysis {
    /// Below this array median (kW) it is night / dawn and relative judgements are skipped.
    public static let minMedianKW = 0.02

    public static func median(_ values: [Double]) -> Double? {
        let v = values.filter(\.isFinite).sorted()
        guard !v.isEmpty else { return nil }
        let m = v.count / 2
        return v.count % 2 == 1 ? v[m] : (v[m - 1] + v[m]) / 2
    }

    /// Population standard deviation.
    public static func standardDeviation(_ values: [Double]) -> Double? {
        let v = values.filter(\.isFinite)
        guard !v.isEmpty else { return nil }
        let mean = v.reduce(0, +) / Double(v.count)
        return (v.map { ($0 - mean) * ($0 - mean) }.reduce(0, +) / Double(v.count)).squareRoot()
    }

    /// Output relative to the median, e.g. −0.3 = 30 % below. nil when the median is too small.
    public static func relativeToMedian(_ kW: Double, median: Double?) -> Double? {
        guard let median, median >= minMedianKW else { return nil }
        return kW / median - 1
    }

    /// `belowPercent` = 40 → low when output < 60 % of the median.
    public static func isLow(_ kW: Double, median: Double?, belowPercent: Double) -> Bool {
        guard let r = relativeToMedian(kW, median: median) else { return false }
        return r < -belowPercent / 100
    }

    /// Stable panel label from the position in the serial-sorted list: "P01", "P02", …
    public static func label(index: Int) -> String { String(format: "P%02d", index + 1) }

    public static func labels(serials: [String]) -> [String: String] {
        Dictionary(uniqueKeysWithValues: serials.sorted().enumerated().map { ($1, label(index: $0)) })
    }

    /// Low-output judgements need a high sun and a working array: below this solar elevation, or
    /// with the array under `minArrayShare` of the rating, differences between panels are mostly
    /// orientation and shading (late afternoon: some panels at 3–6 W while others make 76 W).
    public static let minSunElevation = 20.0
    public static let minArrayShare = 0.15
    /// A low panel must stay low this long (under the conditions above) before it is reported.
    public static let minLowMinutes = 60.0

    public static func lowJudgementAllowed(sunElevation: Double?, arrayKW: Double?, ratedKW: Double) -> Bool {
        if let e = sunElevation, e < minSunElevation { return false }
        guard let a = arrayKW, a.isFinite, ratedKW > 0 else { return false }
        return a >= ratedKW * minArrayShare
    }

    /// Fewest panels of one facing that make a fair comparison (same rule as hot spots).
    public static let minFacingPeers = 3

    /// Median each panel is compared against for "low output".
    /// - With no comparison keys at all (no roof layout, no groups) every panel is compared with the
    ///   whole array, as before.
    /// - Otherwise only within the same key (facing): a panel whose facing has fewer than `minGroup`
    ///   reporting panels, or that has no key, gets no median, so it is never judged low (offline
    ///   still applies). Mixing facings would flag the east and north panels every afternoon.
    public static func peerMedians(_ panels: [(serial: String, group: String?, kW: Double)],
                                   minGroup: Int = minFacingPeers) -> [String: Double] {
        var out: [String: Double] = [:]
        guard panels.contains(where: { $0.group != nil }) else {
            if let all = median(panels.map(\.kW)) { for p in panels { out[p.serial] = all } }
            return out
        }
        var byGroup: [String: [Double]] = [:]
        for p in panels { if let g = p.group { byGroup[g, default: []].append(p.kW) } }
        for p in panels {
            if let g = p.group, let vs = byGroup[g], vs.count >= minGroup, let m = median(vs) { out[p.serial] = m }
        }
        return out
    }

    /// Site PV above this share of the rated power counts as daytime for panel judgements.
    public static let daytimeShare = 0.05

    public static func isDaytime(sitePVKW: Double?, ratedKW: Double) -> Bool {
        guard let pv = sitePVKW, pv.isFinite, ratedKW > 0 else { return false }
        return pv > ratedKW * daytimeShare
    }

    /// Status of one panel in the inventory. The gateway stops listing microinverters at night, so a
    /// missing report only means "offline" once the site has been producing (> 5 % of rated) for
    /// `silentAfter` and the panel has not reported for `silentAfter` either.
    /// - daytimeSince: when site PV last rose above the daytime threshold (nil = unknown / not daytime).
    public static func state(lastReport: Date?, kW: Double, now: Date, sitePVKW: Double?, ratedKW: Double,
                             daytimeSince: Date?, median: Double?, lowPercent: Double,
                             silentAfter: TimeInterval = 1800, sunUp: Bool? = nil) -> PanelState {
        let fresh = lastReport.map { now.timeIntervalSince($0) < silentAfter } ?? false
        // Sun below the horizon at the configured location: night, whatever the meter says.
        guard sunUp != false, isDaytime(sitePVKW: sitePVKW, ratedKW: ratedKW) else {
            return fresh && kW >= minMedianKW ? .producing : .sleeping
        }
        if !fresh {
            let dayLongEnough = daytimeSince.map { now.timeIntervalSince($0) >= silentAfter } ?? false
            return dayLongEnough ? .offline : .sleeping
        }
        return isLow(kW, median: median, belowPercent: lowPercent) ? .low : .producing
    }
}

public enum PanelState: String, Sendable, Codable, CaseIterable {
    case producing, sleeping, low, offline
}
