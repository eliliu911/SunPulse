import Foundation

/// Which days the roof hologram can replay. A past day needs per-panel samples (kept 7 days by
/// sunpulsed); today is always there. Days are `YYYY-MM-DD` in `timeZone`, so they sort as text.
public struct ReplayDays: Equatable, Sendable {
    /// How far back to look for recorded days.
    public static let lookback: TimeInterval = 31 * 86_400
    /// Step of the availability query: hourly buckets are enough to see which days have data.
    public static let probeStep = 3600

    public var today: String
    /// Past days (before today) with per-panel data.
    public var recorded: Set<String>
    public var timeZone: TimeZone

    /// `timestamps`: bucket times of any per-panel series over the lookback (e.g. the median curve).
    public init(timestamps: [Int64], now: Date, timeZone: TimeZone = LocalDay.timeZone) {
        self.timeZone = timeZone
        today = LocalDay.string(now, timeZone: timeZone)
        let t = today
        recorded = Set(timestamps.map { LocalDay.string(Date(timeIntervalSince1970: TimeInterval($0)), timeZone: timeZone) }
            .filter { $0 < t })
    }

    /// The first selectable day (today when nothing older is recorded).
    public var first: String { recorded.min() ?? today }

    /// Today, or a recorded past day. Future days and days without data are not.
    public func isSelectable(_ day: String) -> Bool { day == today || recorded.contains(day) }

    /// The nearest selectable day before / after `day` (skipping days without data).
    public func previous(before day: String) -> String? { recorded.filter { $0 < day }.max() }
    public func next(after day: String) -> String? {
        if let d = recorded.filter({ $0 > day }).min() { return d }
        return day < today ? today : nil
    }

    /// Midnight starting `day` in `timeZone`; nil for a malformed string.
    public static func start(of day: String, timeZone: TimeZone = LocalDay.timeZone) -> Date? {
        let p = day.split(separator: "-").compactMap { Int($0) }
        guard p.count == 3 else { return nil }
        var cal = Calendar(identifier: .gregorian); cal.timeZone = timeZone
        return cal.date(from: DateComponents(year: p[0], month: p[1], day: p[2]))
    }

    /// The query window for one day: midnight to the next midnight (23 or 25 hours across a DST
    /// change); for today, midnight to just after `now`.
    public static func window(day: String, now: Date, timeZone: TimeZone = LocalDay.timeZone) -> (start: Date, end: Date, isToday: Bool)? {
        guard let start = start(of: day, timeZone: timeZone) else { return nil }
        var cal = Calendar(identifier: .gregorian); cal.timeZone = timeZone
        let next = cal.date(byAdding: .day, value: 1, to: start) ?? start.addingTimeInterval(86_400)
        let isToday = day == LocalDay.string(now, timeZone: timeZone)
        return (start, isToday ? min(next, now.addingTimeInterval(60)) : next, isToday)
    }
}

/// A few recently loaded days, least recently used dropped first. Today is never cached by the
/// caller (it keeps changing).
public struct DayCache<Value> {
    public let capacity: Int
    private var values: [String: Value] = [:]
    private var order: [String] = []
    public init(capacity: Int = 4) { self.capacity = max(1, capacity) }

    public mutating func get(_ day: String) -> Value? {
        guard let v = values[day] else { return nil }
        order.removeAll { $0 == day }; order.append(day)
        return v
    }

    public mutating func put(_ day: String, _ v: Value) {
        values[day] = v
        order.removeAll { $0 == day }; order.append(day)
        while order.count > capacity { values[order.removeFirst()] = nil }
    }

    public var days: [String] { order }
}

/// Maps times of the displayed day to x on the replay track and back, both clamped to the track:
/// the playhead can never be drawn outside it (e.g. over the controls) and a click past either
/// end picks the day's first / last instant.
public struct TimelineScale: Equatable, Sendable {
    public var start: Date
    /// Seconds the track spans (23 / 24 / 25 hours).
    public var span: TimeInterval
    public var width: Double
    public init(start: Date, span: TimeInterval, width: Double) {
        self.start = start; self.span = max(1, span); self.width = max(0, width)
    }
    public var end: Date { start.addingTimeInterval(span) }
    public func contains(_ t: Date) -> Bool { t >= start && t <= end }
    public func x(_ t: Date) -> Double { min(max(0, t.timeIntervalSince(start) / span), 1) * width }
    public func time(_ x: Double) -> Date {
        start.addingTimeInterval(span * min(max(0, x / max(1, width)), 1))
    }
}
