import Foundation

/// Which `panel.silent` conditions hold now. Three rules keep a gateway-side data gap from
/// becoming a burst of alerts:
/// - When at least half of the panels (and at least `minGroup`) are silent together, it is one
///   site-level alert (no device; params count / total / minutes), not one per panel.
/// - A panel is overdue from the later of its last report and the start of today's production,
///   so a morning gap does not read "915 minutes" (counted from last evening).
/// - Once silent, a panel stays silent until it reports again: a dip of the site's output that
///   briefly makes the state "sleeping" does not resolve and re-raise the alert.
public enum PanelSilence {
    public struct Panel: Sendable, Equatable {
        public var serial: String
        public var label: String
        public var lastReport: Date
        /// The panel state says offline now.
        public var offline: Bool
        /// No report within the silence window (offline, or sleeping without a recent report).
        public var stale: Bool
        public init(serial: String, label: String, lastReport: Date, offline: Bool, stale: Bool) {
            self.serial = serial; self.label = label; self.lastReport = lastReport; self.offline = offline; self.stale = stale
        }
    }

    public static let minGroup = 3
    public static let groupShare = 0.5

    /// `held`: keys of this rule that held in the previous round or are still open.
    public static func conditions(code: String, panels: [Panel], daytimeSince: Date?, held: Set<AlertKey>,
                                  now: Date) -> [AlertKey: AlertEngine.Condition] {
        let groupKey = AlertKey(code)
        let silent = panels.filter { p in
            p.offline || (p.stale && (held.contains(AlertKey(code, p.serial)) || held.contains(groupKey)))
        }
        guard !silent.isEmpty else { return [:] }
        func start(_ p: Panel) -> Date { max(p.lastReport, daytimeSince ?? p.lastReport) }
        func minutes(_ since: Date) -> String { String(Int(max(0, now.timeIntervalSince(since)) / 60)) }
        let total = panels.count
        if silent.count >= max(minGroup, Int((Double(total) * groupShare).rounded(.up))) {
            let since = silent.map(start).min() ?? now
            return [groupKey: .init(params: ["count": String(silent.count), "total": String(total), "minutes": minutes(since)],
                                    since: since)]
        }
        var out: [AlertKey: AlertEngine.Condition] = [:]
        for p in silent {
            let since = start(p)
            out[AlertKey(code, p.serial)] = .init(params: ["panel": p.label, "minutes": minutes(since)], since: since)
        }
        return out
    }
}
