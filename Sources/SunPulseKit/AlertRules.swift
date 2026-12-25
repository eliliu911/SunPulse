import Foundation

/// The alert centre's rules: what each one watches, its level, default threshold and default
/// switch. Thresholds and switches are stored in the settings table (`alerts.rule.<id>`, JSON
/// `{"on": true, "min": 15, "value": 70}`); missing fields fall back to these defaults.
public struct AlertRule: Sendable, Equatable, Identifiable {
    public enum ID: String, Sendable, CaseIterable, Codable {
        case gatewayOffline = "gateway.offline"
        /// The early, yellow stage of `gateway.offline` (menu bar only, no notification).
        case gatewayOfflinePending = "gateway.offline_pending"
        /// Judged by the app: it cannot reach sunpulsed.
        case serviceStopped = "service.stopped"
        case meterStale = "meter.stale"
        case panelSilent = "panel.silent"
        case panelLow = "panel.low_output"
        case panelHotspot = "panel.hotspot"
        case siteLowMidday = "site.low_midday"
        case siteTodayLow = "site.today_low"
        case gatewayReboots = "gateway.reboots"
        case gatewayFlashFull = "gateway.flash_full"
        case nightImport = "consumption.night_import"
    }
    public enum Category: String, Sendable, CaseIterable { case connection, panels, gateway, consumption }
    /// What `value` measures (for the settings field).
    public enum Unit: String, Sendable { case percentOfMedian, celsius, percentOfClearSky, percentOfMedianDay, count, percent, kW }

    public var id: ID
    public var category: Category
    public var level: AlertEvent.Level
    public var defaultOn: Bool
    /// How long the condition must hold (minutes); nil = at once.
    public var defaultMinutes: Double?
    public var defaultValue: Double?
    public var unit: Unit?
    /// Only judged between sunrise + 1 h and sunset − 1 h.
    public var daytimeOnly = false
    /// Hangs under an open gateway.offline alert instead of being reported on its own.
    public var dependsOnGateway = false
    /// Not built yet (shown greyed out in Settings with the version that brings it).
    public var availableFrom: String?
    /// The alert code this rule raises.
    public var code: String { id == .gatewayOfflinePending ? ID.gatewayOffline.rawValue : id.rawValue }

    public static let all: [AlertRule] = [
        AlertRule(id: .gatewayOffline, category: .connection, level: .critical, defaultOn: true, defaultMinutes: 15),
        AlertRule(id: .gatewayOfflinePending, category: .connection, level: .warning, defaultOn: true, defaultMinutes: 5),
        AlertRule(id: .serviceStopped, category: .connection, level: .critical, defaultOn: true, defaultMinutes: 2),
        AlertRule(id: .meterStale, category: .connection, level: .warning, defaultOn: true, defaultMinutes: 20,
                  dependsOnGateway: true),
        AlertRule(id: .panelSilent, category: .panels, level: .warning, defaultOn: true, defaultMinutes: 30,
                  daytimeOnly: true, dependsOnGateway: true),
        AlertRule(id: .panelLow, category: .panels, level: .warning, defaultOn: true, defaultMinutes: 30, defaultValue: 70,
                  unit: .percentOfMedian, daytimeOnly: true, dependsOnGateway: true),
        AlertRule(id: .panelHotspot, category: .panels, level: .warning, defaultOn: true, defaultMinutes: 30, defaultValue: 8,
                  unit: .celsius, daytimeOnly: true, dependsOnGateway: true),
        AlertRule(id: .siteLowMidday, category: .panels, level: .info, defaultOn: true, defaultMinutes: 120, defaultValue: 50,
                  unit: .percentOfClearSky, daytimeOnly: true, dependsOnGateway: true, availableFrom: "0.9.2"),
        AlertRule(id: .siteTodayLow, category: .panels, level: .info, defaultOn: false, defaultMinutes: nil, defaultValue: 60,
                  unit: .percentOfMedianDay, dependsOnGateway: true, availableFrom: "0.9.2"),
        AlertRule(id: .gatewayReboots, category: .gateway, level: .info, defaultOn: true, defaultMinutes: nil, defaultValue: 3,
                  unit: .count),
        AlertRule(id: .gatewayFlashFull, category: .gateway, level: .info, defaultOn: true, defaultMinutes: nil, defaultValue: 90,
                  unit: .percent),
        AlertRule(id: .nightImport, category: .consumption, level: .info, defaultOn: false, defaultMinutes: 30, defaultValue: 3,
                  unit: .kW, dependsOnGateway: true),
    ]

    public static func rule(_ id: ID) -> AlertRule { all.first { $0.id == id }! }

    /// Recovery has to hold this long before an alert counts as resolved.
    public static let recoveryDebounce: TimeInterval = 300
    /// A rule that fails this long is an alert of its own (a busy database for a moment is not).
    public static let failedAfter: TimeInterval = 600
    /// Alerts (and their history) are kept for a year.
    public static let retention: TimeInterval = 365 * 86_400
}

/// A rule's stored switch and thresholds.
public struct AlertRuleConfig: Codable, Sendable, Equatable {
    public var on: Bool
    public var min: Double?
    public var value: Double?
    public init(on: Bool, min: Double? = nil, value: Double? = nil) { self.on = on; self.min = min; self.value = value }

    public var minutes: TimeInterval { (min ?? 0) * 60 }

    public static func key(_ id: AlertRule.ID) -> String { "alerts.rule." + id.rawValue }

    /// Clamps thresholds to sane ranges (a typo cannot make a rule fire every second).
    public func clamped(for rule: AlertRule) -> AlertRuleConfig {
        var c = self
        if rule.defaultMinutes != nil { c.min = Swift.min(Swift.max(c.min ?? rule.defaultMinutes ?? 0, 1), 24 * 60) } else { c.min = nil }
        if let v = c.value ?? rule.defaultValue, rule.unit != nil {
            let range: ClosedRange<Double> = switch rule.unit! {
            case .percentOfMedian, .percentOfClearSky, .percentOfMedianDay: 10...95
            case .celsius: 2...30
            case .count: 1...50
            case .percent: 50...100
            case .kW: 0.1...50
            }
            c.value = Swift.min(Swift.max(v, range.lowerBound), range.upperBound)
        } else { c.value = nil }
        return c
    }
}

/// How alerts reach the user (all in the settings table, so they travel with the site's data).
public struct AlertNotifyPrefs: Sendable, Equatable {
    public enum Key {
        public static let menuBar = "alerts.notify.menuBar"
        public static let system = "alerts.notify.system"
        public static let sound = "alerts.notify.sound"
        public static let dailySummary = "alerts.notify.dailySummary"
        public static let repeatCritical = "alerts.notify.repeatCritical"
        public static let recovery = "alerts.notify.recovery"
        public static let dndOn = "alerts.dnd.on"
        public static let dndStart = "alerts.dnd.start"
        public static let dndEnd = "alerts.dnd.end"
        public static let dndAllowCritical = "alerts.dnd.allowCritical"
    }
    public var menuBar = true
    public var system = true
    /// Sound for critical alerts only.
    public var sound = false
    public var dailySummary = false
    /// Unacknowledged critical alerts notify again every 30 minutes.
    public var repeatCritical = true
    public var recovery = true
    public var dndOn = true
    /// Minutes after midnight.
    public var dndStart = 22 * 60
    public var dndEnd = 7 * 60
    /// Critical alerts still notify during Do Not Disturb.
    public var dndAllowCritical = true
    public init() {}

    public static let repeatInterval: TimeInterval = 30 * 60

    /// "22:00" → 1320.
    public static func minutes(_ s: String?) -> Int? {
        guard let s else { return nil }
        let p = s.split(separator: ":").compactMap { Int($0) }
        guard p.count == 2, (0..<24).contains(p[0]), (0..<60).contains(p[1]) else { return nil }
        return p[0] * 60 + p[1]
    }
    public static func text(_ m: Int) -> String { String(format: "%02d:%02d", (m / 60) % 24, m % 60) }

    /// Is `date` inside the quiet hours (which may wrap past midnight)?
    public func inQuietHours(_ date: Date, timeZone: TimeZone = .current) -> Bool {
        guard dndOn, dndStart != dndEnd else { return false }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let c = cal.dateComponents([.hour, .minute], from: date)
        let m = (c.hour ?? 0) * 60 + (c.minute ?? 0)
        return dndStart < dndEnd ? (m >= dndStart && m < dndEnd) : (m >= dndStart || m < dndEnd)
    }
}

extension SiteSettings {
    /// The rule's effective switch and thresholds (stored JSON over the defaults; the older
    /// `panels.lowPercent` / `panels.alertMinutes` / `panels.hotspotDeltaC` keys seed the panel rules).
    public func alertRule(_ id: AlertRule.ID) -> AlertRuleConfig {
        let rule = AlertRule.rule(id)
        var c = AlertRuleConfig(on: rule.defaultOn, min: rule.defaultMinutes, value: rule.defaultValue)
        switch id {
        case .panelLow: if let p = double(Key.panelLowPercent) { c.value = 100 - p }
        case .panelSilent: if let m = double(Key.panelAlertMinutes) { c.min = m }
        case .panelHotspot: if let d = double(Key.hotspotDeltaC) { c.value = d }
        default: break
        }
        if let json = self[AlertRuleConfig.key(id)], let stored = try? JSONDecoder().decode(StoredRule.self, from: Data(json.utf8)) {
            if let on = stored.on { c.on = on }
            if let m = stored.min { c.min = m }
            if let v = stored.value { c.value = v }
        }
        if rule.availableFrom != nil { c.on = false }
        return c.clamped(for: rule)
    }

    /// JSON to store for a rule.
    public static func alertRuleJSON(_ c: AlertRuleConfig) -> String {
        let e = JSONEncoder(); e.outputFormatting = [.sortedKeys]
        return String(decoding: (try? e.encode(c)) ?? Data("{}".utf8), as: UTF8.self)
    }

    private struct StoredRule: Decodable { var on: Bool?; var min: Double?; var value: Double? }

    public var alertNotify: AlertNotifyPrefs {
        typealias K = AlertNotifyPrefs.Key
        var p = AlertNotifyPrefs()
        p.menuBar = bool(K.menuBar) ?? p.menuBar
        p.system = bool(K.system) ?? p.system
        p.sound = bool(K.sound) ?? p.sound
        p.dailySummary = bool(K.dailySummary) ?? p.dailySummary
        p.repeatCritical = bool(K.repeatCritical) ?? p.repeatCritical
        p.recovery = bool(K.recovery) ?? p.recovery
        p.dndOn = bool(K.dndOn) ?? p.dndOn
        p.dndStart = AlertNotifyPrefs.minutes(self[K.dndStart]) ?? p.dndStart
        p.dndEnd = AlertNotifyPrefs.minutes(self[K.dndEnd]) ?? p.dndEnd
        p.dndAllowCritical = bool(K.dndAllowCritical) ?? p.dndAllowCritical
        return p
    }
}

/// Panel rules are judged between sunrise + 1 h and sunset − 1 h (computed locally).
public enum AlertDaytime {
    public static func window(on date: Date, latitude: Double, longitude: Double, timeZone: TimeZone) -> ClosedRange<Date>? {
        let d = SolarClock.day(for: date, latitude: latitude, longitude: longitude, timeZone: timeZone)
        switch d.kind {
        case .polarNight: return nil
        case .midnightSun:
            var cal = Calendar(identifier: .gregorian); cal.timeZone = timeZone
            let start = cal.startOfDay(for: date)
            return start...start.addingTimeInterval(86_399)
        case .normal:
            guard let r = d.sunrise, let s = d.sunset else { return nil }
            let a = r.addingTimeInterval(3600), b = s.addingTimeInterval(-3600)
            return a < b ? a...b : nil
        }
    }

    public static func contains(_ date: Date, latitude: Double, longitude: Double, timeZone: TimeZone) -> Bool {
        window(on: date, latitude: latitude, longitude: longitude, timeZone: timeZone)?.contains(date) ?? false
    }
}
