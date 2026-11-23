import Foundation

/// Sunrise, sunset, solar noon, civil twilight and solar elevation from the NOAA solar position
/// equations (the ones behind NOAA's Solar Calculator). Pure local computation: the location never
/// leaves the Mac. Accurate to about a minute between ±72° latitude.
public enum SolarClock {
    /// Apparent sunrise / sunset: centre of the disc 0.833° below the horizon (refraction + radius).
    public static let horizon = -0.833
    /// Civil twilight: sun 6° below the horizon.
    public static let civil = -6.0

    public struct Day: Equatable, Sendable {
        public enum Kind: Equatable, Sendable { case normal, midnightSun, polarNight }
        public var kind: Kind
        public var sunrise: Date?
        public var sunset: Date?
        public var solarNoon: Date
        /// Start / end of civil twilight (nil when the sun never reaches −6° / never goes below it).
        public var civilDawn: Date?
        public var civilDusk: Date?
    }

    /// The solar day for the calendar date of `date` in `timeZone`.
    public static func day(for date: Date, latitude: Double, longitude: Double, timeZone: TimeZone) -> Day {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let c = cal.dateComponents([.year, .month, .day], from: date)
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        let base = utc.date(from: DateComponents(year: c.year, month: c.month, day: c.day))!
        // Solar noon of that date, refined once at the noon instant.
        var noon = base.addingTimeInterval(noonMinutes(at: base.addingTimeInterval(43_200), longitude: longitude) * 60)
        noon = base.addingTimeInterval(noonMinutes(at: noon, longitude: longitude) * 60)
        if noon.timeIntervalSince(base) > 36 * 3600 { noon -= 86_400 } // far-east wrap
        if noon.timeIntervalSince(base) < -12 * 3600 { noon += 86_400 }

        let rise = crossing(elevation: horizon, near: noon, rising: true, latitude: latitude, longitude: longitude)
        let set = crossing(elevation: horizon, near: noon, rising: false, latitude: latitude, longitude: longitude)
        let kind: Day.Kind
        switch (rise, set) {
        case (.time(let r), .time(let s)):
            return Day(kind: .normal, sunrise: r, sunset: s, solarNoon: noon,
                       civilDawn: crossing(elevation: civil, near: noon, rising: true, latitude: latitude, longitude: longitude).date,
                       civilDusk: crossing(elevation: civil, near: noon, rising: false, latitude: latitude, longitude: longitude).date)
        case (.alwaysAbove, _), (_, .alwaysAbove): kind = .midnightSun
        default: kind = .polarNight
        }
        return Day(kind: kind, sunrise: nil, sunset: nil, solarNoon: noon,
                   civilDawn: crossing(elevation: civil, near: noon, rising: true, latitude: latitude, longitude: longitude).date,
                   civilDusk: crossing(elevation: civil, near: noon, rising: false, latitude: latitude, longitude: longitude).date)
    }

    /// Geometric solar elevation in degrees (no refraction).
    public static func elevation(at date: Date, latitude: Double, longitude: Double) -> Double {
        let s = state(at: date)
        let minutes = date.timeIntervalSince1970.truncatingRemainder(dividingBy: 86_400) / 60
        let tst = (minutes + s.eqTime + 4 * longitude).truncatingRemainder(dividingBy: 1440)
        var ha = tst / 4 - 180
        if ha < -180 { ha += 360 }
        let phi = latitude * rad, d = s.decl * rad
        let cosZ = sin(phi) * sin(d) + cos(phi) * cos(d) * cos(ha * rad)
        return 90 - acos(min(1, max(-1, cosZ))) / rad
    }

    /// Sun above the apparent horizon (between sunrise and sunset).
    public static func isUp(at date: Date, latitude: Double, longitude: Double) -> Bool {
        elevation(at: date, latitude: latitude, longitude: longitude) > horizon
    }

    /// When the sun's elevation crosses `elevation` (degrees) on the morning (`rising`) or evening
    /// side of `noon`; nil if it stays above or below all day.
    public static func time(elevation: Double, near noon: Date, rising: Bool, latitude: Double, longitude: Double) -> Date? {
        crossing(elevation: elevation, near: noon, rising: rising, latitude: latitude, longitude: longitude).date
    }

    // MARK: NOAA equations

    private static let rad = Double.pi / 180

    private struct SunState { var decl: Double; var eqTime: Double }

    private static func state(at date: Date) -> SunState {
        let jd = date.timeIntervalSince1970 / 86_400 + 2_440_587.5
        let t = (jd - 2_451_545) / 36_525
        let l0 = (280.46646 + t * (36_000.76983 + t * 0.0003032)).truncatingRemainder(dividingBy: 360)
        let m = 357.52911 + t * (35_999.05029 - 0.0001537 * t)
        let e = 0.016708634 - t * (0.000042037 + 0.0000001267 * t)
        let c = sin(m * rad) * (1.914602 - t * (0.004817 + 0.000014 * t))
            + sin(2 * m * rad) * (0.019993 - 0.000101 * t) + sin(3 * m * rad) * 0.000289
        let omega = 125.04 - 1934.136 * t
        let lambda = l0 + c - 0.00569 - 0.00478 * sin(omega * rad)
        let eps0 = 23 + (26 + (21.448 - t * (46.815 + t * (0.00059 - t * 0.001813))) / 60) / 60
        let eps = eps0 + 0.00256 * cos(omega * rad)
        let decl = asin(sin(eps * rad) * sin(lambda * rad)) / rad
        let y = pow(tan(eps * rad / 2), 2)
        let eq = 4 / rad * (y * sin(2 * l0 * rad) - 2 * e * sin(m * rad) + 4 * e * y * sin(m * rad) * cos(2 * l0 * rad)
                            - 0.5 * y * y * sin(4 * l0 * rad) - 1.25 * e * e * sin(2 * m * rad))
        return SunState(decl: decl, eqTime: eq)
    }

    /// Solar noon in minutes after the UTC midnight of `date`'s UTC day... relative to that midnight.
    private static func noonMinutes(at date: Date, longitude: Double) -> Double {
        720 - 4 * longitude - state(at: date).eqTime
    }

    private enum Crossing { case time(Date), alwaysAbove, alwaysBelow
        var date: Date? { if case .time(let d) = self { d } else { nil } }
    }

    private static func crossing(elevation: Double, near noon: Date, rising: Bool,
                                 latitude: Double, longitude: Double) -> Crossing {
        var t = noon
        for _ in 0..<3 { // iterate: re-evaluate declination / equation of time at the event
            let s = state(at: t)
            let phi = latitude * rad, d = s.decl * rad
            let cosH = (sin(elevation * rad) - sin(phi) * sin(d)) / (cos(phi) * cos(d))
            if cosH < -1 { return .alwaysAbove }
            if cosH > 1 { return .alwaysBelow }
            let h = acos(cosH) / rad // degrees
            let localNoon = noon.addingTimeInterval((state(at: noon).eqTime - s.eqTime) * 60)
            t = localNoon.addingTimeInterval((rising ? -h : h) * 4 * 60)
        }
        return .time(t)
    }
}
