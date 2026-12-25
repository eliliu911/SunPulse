import Foundation
import SunPulseKit

/// What the menu bar shows for the open alerts.
public enum MenuBarAlert: Equatable, Sendable {
    case none
    /// Yellow dot: a warning (or a pending stage, e.g. gateway offline for 5 minutes).
    case warning
    /// Red: flashing until acknowledged (or muted), then solid.
    case critical(acknowledged: Bool)

    public static func from(_ alerts: [APIAlert], now: Date, enabled: Bool = true) -> MenuBarAlert {
        guard enabled else { return .none }
        let top = alerts.filter { $0.isOpen && $0.parentID == nil }
        let critical = top.filter { $0.level == "critical" && !$0.isPending }
        if !critical.isEmpty {
            return .critical(acknowledged: critical.allSatisfy { $0.isAcknowledged || $0.isMuted(at: now) })
        }
        if top.contains(where: { $0.level == "warning" || ($0.level == "critical" && $0.isPending) }) { return .warning }
        return .none
    }

    /// Red shown in this frame: always when solid; every other second while flashing, unless the
    /// user asked to reduce motion.
    public func redVisible(now: Date, reduceMotion: Bool) -> Bool {
        guard case .critical(let acked) = self else { return false }
        if acked || reduceMotion { return true }
        return Int(now.timeIntervalSince1970) % 2 == 0
    }
}

/// Decides which system notifications to post. Pure: the app persists `State` between runs and
/// hands the result to UNUserNotificationCenter.
public enum AlertNotifier {
    public struct Record: Codable, Equatable, Sendable {
        /// Last notification for this alert (epoch s); nil = seen but not notified.
        public var notifiedAt: Int64?
        /// Level of the last notification (escalation notifies again).
        public var level: String?
        /// A critical notification went out, so recovery is announced.
        public var criticalNotified = false
        public var recoverySent = false
        public init(notifiedAt: Int64? = nil, level: String? = nil, criticalNotified: Bool = false, recoverySent: Bool = false) {
            self.notifiedAt = notifiedAt; self.level = level; self.criticalNotified = criticalNotified; self.recoverySent = recoverySent
        }
    }

    public struct State: Codable, Equatable, Sendable {
        public var records: [Int64: Record] = [:]
        public init() {}
    }

    public enum Kind: String, Sendable { case new, reminder, recovered }

    public struct Note: Equatable, Sendable {
        public var alertID: Int64
        public var kind: Kind
        public var level: String
        public var sound: Bool
        /// Duration for "recovered after X minutes".
        public var minutes: Int?
    }

    static func notifiable(_ level: String) -> Bool { level == "critical" || level == "warning" }

    /// - listKnown: `alerts` is what the service holds. false until it has answered after the app
    ///   started (an update restarts both): an alert missing from the list is then not over, and
    ///   forgetting it would notify the user of it again.
    public static func decide(_ alerts: [APIAlert], listKnown: Bool = true, prefs: AlertNotifyPrefs, now: Date,
                              timeZone: TimeZone = LocalDay.timeZone, state: inout State) -> [Note] {
        var notes: [Note] = []
        let t = Int64(now.timeIntervalSince1970)
        let quiet = prefs.inQuietHours(now, timeZone: timeZone)
        func allowed(_ level: String) -> Bool {
            guard prefs.system else { return false }
            if quiet { return level == "critical" && prefs.dndAllowCritical }
            return true
        }

        for a in alerts {
            var r = state.records[a.id] ?? Record()
            defer { state.records[a.id] = r }

            if !a.isOpen {
                // Recovery of a critical alert the user was told about.
                if r.criticalNotified, !r.recoverySent {
                    r.recoverySent = true
                    if prefs.recovery, allowed("critical") {
                        notes.append(Note(alertID: a.id, kind: .recovered, level: a.level, sound: false, minutes: a.minutes(now: now)))
                    }
                }
                continue
            }
            // Yellow-only stages, info, grouped children and muted alerts: listed, never notified.
            guard !a.isPending, notifiable(a.level), a.parentID == nil, !a.isMuted(at: now) else { continue }

            let escalated = r.level != nil && r.level != a.level && a.level == "critical"
            if r.level == nil, a.isAcknowledged {
                r.level = a.level // the user has dealt with it: not news (an escalation clears the acknowledgement)
            } else if r.level == nil || escalated {
                r.level = a.level
                guard allowed(a.level) else { continue } // quiet hours: recorded, not sent later
                r.notifiedAt = t
                if a.level == "critical" { r.criticalNotified = true }
                notes.append(Note(alertID: a.id, kind: .new, level: a.level, sound: a.level == "critical" && prefs.sound))
            } else if a.level == "critical", prefs.repeatCritical, !a.isAcknowledged {
                let last = r.notifiedAt ?? 0
                guard Double(t - last) >= AlertNotifyPrefs.repeatInterval, allowed("critical") else { continue }
                r.notifiedAt = t
                r.criticalNotified = true
                notes.append(Note(alertID: a.id, kind: .reminder, level: a.level, sound: prefs.sound))
            }
        }
        // Forget alerts that are gone from the list and done with.
        if listKnown {
            let ids = Set(alerts.map(\.id))
            state.records = state.records.filter { ids.contains($0.key) || !($0.value.recoverySent || !$0.value.criticalNotified) }
        }
        if state.records.count > 500 {
            state.records = Dictionary(uniqueKeysWithValues: state.records.sorted { $0.key > $1.key }.prefix(500).map { ($0.key, $0.value) })
        }
        return notes
    }
}

/// History export (UTF-8 CSV with a header row; text already localized by the caller).
public enum AlertCSV {
    public static func csv(_ rows: [[String]]) -> String {
        rows.map { $0.map(field).joined(separator: ",") }.joined(separator: "\r\n") + "\r\n"
    }
    static func field(_ s: String) -> String {
        // Leading = + - @ would be formulas in spreadsheet apps.
        var v = s
        if let f = v.first, "=+-@".contains(f) { v = "'" + v }
        guard v.contains(where: { $0 == "," || $0 == "\"" || $0 == "\n" || $0 == "\r" }) else { return v }
        return "\"" + v.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }
}
