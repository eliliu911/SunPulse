import Foundation

/// Day / night state shared by the energy flow, menu bar, popover, KPI and panel views.
/// With a location: the sun's elevation (below −0.833° = night), twilight = within 30 min of
/// sunrise / sunset. Without one: PV below max(0.05 kW, 1 % of the rating) = night.
public enum DayPhase: String, Sendable, Equatable {
    case day, sunrise, sunset, night

    public static let nightThresholdKW = 0.05
    public static let twilight: TimeInterval = 30 * 60

    public var isNight: Bool { self == .night }

    /// SF Symbol for the solar node / menu bar icon.
    public var symbol: String {
        switch self {
        case .day: "sun.max.fill"
        case .sunrise: "sunrise.fill"
        case .sunset: "sunset.fill"
        case .night: "moon.stars.fill"
        }
    }

    public static func current(at now: Date, latitude: Double?, longitude: Double?, timeZone: TimeZone = .current,
                               pvKW: Double?, ratedKW: Double?) -> DayPhase {
        let producing = (pvKW ?? 0) >= nightThresholdKW
        guard let latitude, let longitude else {
            return (pvKW ?? 0) < max(nightThresholdKW, (ratedKW ?? 0) * 0.01) ? .night : .day
        }
        let day = SolarClock.day(for: now, latitude: latitude, longitude: longitude, timeZone: timeZone)
        if let rise = day.sunrise, abs(now.timeIntervalSince(rise)) <= twilight { return .sunrise }
        if let set = day.sunset, abs(now.timeIntervalSince(set)) <= twilight { return .sunset }
        if SolarClock.isUp(at: now, latitude: latitude, longitude: longitude) { return .day }
        // Never a moon while the array produces (an estimated location can be off by an hour).
        guard !producing else {
            let noon = day.solarNoon
            return now < noon ? .sunrise : .sunset
        }
        return .night
    }

    /// Next sunrise after `now` (up to two days ahead; nil in polar night or without a location).
    public static func nextSunrise(after now: Date, latitude: Double, longitude: Double, timeZone: TimeZone = .current) -> Date? {
        for offset in 0..<3 {
            let d = SolarClock.day(for: now.addingTimeInterval(Double(offset) * 86_400), latitude: latitude,
                                   longitude: longitude, timeZone: timeZone)
            if let r = d.sunrise, r > now { return r }
        }
        return nil
    }

    /// Rough longitude from the time zone's standard offset (15° per hour); used only to centre the
    /// timeline's sun arc when no location is set.
    public static func approximateLongitude(_ tz: TimeZone, at date: Date = Date()) -> Double {
        let std = Double(tz.secondsFromGMT(for: date)) - tz.daylightSavingTimeOffset(for: date)
        return std / 3600 * 15
    }
}
