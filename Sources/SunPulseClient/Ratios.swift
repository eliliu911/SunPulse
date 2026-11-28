import Foundation

/// Energy ratios for a period (e.g. today).
public enum EnergyRatios {
    /// Share of solar energy used on site: (pv − exported) / pv. nil without production.
    public static func selfConsumption(_ e: APIEnergy) -> Double? {
        guard e.pvKWh > 0 else { return nil }
        return clamp((e.pvKWh - e.exportedKWh) / e.pvKWh)
    }

    /// Share of household use covered by solar: (load − imported) / load. nil without use.
    public static func selfSufficiency(_ e: APIEnergy) -> Double? {
        guard e.loadKWh > 0 else { return nil }
        return clamp((e.loadKWh - e.importedKWh) / e.loadKWh)
    }

    /// Imported − exported (positive = net consumer from the grid).
    public static func netGrid(_ e: APIEnergy) -> Double { e.importedKWh - e.exportedKWh }

    /// Share of current home load supplied by solar (0…1); nil when load is unknown or zero.
    public static func solarShareNow(_ live: APILive) -> Double? {
        guard let load = live.loadKW, load > 0 else { return nil }
        return clamp(live.solarToHomeKW / load)
    }

    static func clamp(_ x: Double) -> Double { min(1, max(0, x)) }
}

public enum LocalDay {
    /// The site's time zone: every day boundary and clock time in the app uses it, because
    /// sunpulsed buckets days in it too. The app sets it with `use(_:)`; it is the process's
    /// default zone, so `Calendar.current` and `DateFormatter` follow it as well.
    public static var timeZone: TimeZone { NSTimeZone.default }
    public static func use(_ tz: TimeZone) {
        if NSTimeZone.default.identifier != tz.identifier { NSTimeZone.default = tz }
    }
    /// Gregorian calendar in the site's zone.
    public static var calendar: Calendar { calendar(timeZone) }
    public static func calendar(_ tz: TimeZone) -> Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = tz
        cal.locale = Locale.autoupdatingCurrent
        cal.firstWeekday = Calendar.autoupdatingCurrent.firstWeekday
        return cal
    }
    /// Start of the next local day (23 or 25 hours after `start` on a DST change).
    public static func end(_ date: Date, timeZone: TimeZone = LocalDay.timeZone) -> Date {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let s = cal.startOfDay(for: date)
        return cal.date(byAdding: .day, value: 1, to: s) ?? s.addingTimeInterval(86_400)
    }
    /// The start of each hour of the local day of `date` (23–25 of them).
    public static func hours(_ date: Date, timeZone: TimeZone = LocalDay.timeZone) -> [Date] {
        let s = start(date, timeZone: timeZone), e = end(date, timeZone: timeZone)
        return stride(from: s.timeIntervalSince1970, to: e.timeIntervalSince1970, by: 3600).map { Date(timeIntervalSince1970: $0) }
    }

    /// `YYYY-MM-DD` for `date` in `timeZone` (matches sunpulsed's daily buckets).
    public static func string(_ date: Date, timeZone: TimeZone = LocalDay.timeZone) -> String {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let c = cal.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    public static func start(_ date: Date, timeZone: TimeZone = LocalDay.timeZone) -> Date {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        return cal.startOfDay(for: date)
    }
}
