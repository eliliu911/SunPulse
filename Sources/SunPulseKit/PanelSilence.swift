import Foundation

/// Which `panel.silent` conditions hold now. The rules keep a gateway-side data gap from becoming a
/// burst of alerts:
/// - Panels that went silent together (at least `minGroup`, last heard within `sameMoment`, or on the
///   same earlier evening) are one site-level alert (no device; params count / total / minutes, and
///   the panels' labels while they are fewer than half), not one per panel. The same goes for half of
///   the panels or more, whenever each of them went silent.
/// - That alert keeps its panels until they report again, so a recovery in steps does not end in
///   single alerts for the last ones.
/// - A panel silent since an earlier day counts from the start of today's production, so a morning
///   gap does not read "915 minutes". Once an alert has begun, its beginning stays.
/// - Once silent, a panel stays silent until it reports again: a dip of the site's output that
///   briefly makes the state "sleeping" does not resolve and re-raise the alert, nor does a night.
/// - A panel with an open alert of its own keeps it: a later gap of other panels does not take it over.
public enum PanelSilence {
    public struct Panel: Sendable, Equatable {
        public var serial: String
        public var label: String
        public var lastReport: Date
        /// The panel state says offline now.
        public var offline: Bool
        public init(serial: String, label: String, lastReport: Date, offline: Bool) {
            self.serial = serial; self.label = label; self.lastReport = lastReport; self.offline = offline
        }
    }

    public static let minGroup = 3
    public static let groupShare = 0.5
    /// Last reports this close count as one moment (at most a third of the silence window).
    public static let sameMoment: TimeInterval = 600
    /// Panels stop in the evening one after another, as the shade reaches them.
    public static let sameEvening: TimeInterval = 6 * 3600

    /// - dayStart: local midnight; - daytimeSince: when the current production began;
    /// - held: subjects of this rule that held in the previous round or are still open, with their beginning;
    /// - open: those of them that are open alerts;
    /// - window: how long without a report makes a panel silent.
    public static func conditions(code: String, panels: [Panel], dayStart: Date, daytimeSince: Date?,
                                  held: [AlertKey: Date], open: Set<AlertKey> = [], silentAfter window: TimeInterval,
                                  now: Date) -> [AlertKey: AlertEngine.Condition] {
        let groupKey = AlertKey(code)
        let groupSince = held[groupKey]
        let moment = min(sameMoment, window / 3)
        func heldSince(_ p: Panel) -> Date? { held[AlertKey(code, p.serial)] }
        func hasOwn(_ p: Panel) -> Bool { open.contains(AlertKey(code, p.serial)) }
        func quiet(_ p: Panel) -> TimeInterval { now.timeIntervalSince(p.lastReport) }
        /// Silent since the open group alert, or silent today while it is open. Not: a healthy panel
        /// that has yet to report this morning while an older group alert is open.
        func inGroup(_ p: Panel) -> Bool {
            groupSince.map { p.lastReport <= $0.addingTimeInterval(moment) || p.lastReport >= dayStart } ?? false
        }

        let silent = panels.filter { p in
            p.offline || (quiet(p) >= window && (heldSince(p) != nil || inGroup(p)))
        }
        guard !silent.isEmpty else { return [:] }

        func together(_ a: Panel, _ b: Panel) -> Bool {
            let apart = abs(a.lastReport.timeIntervalSince(b.lastReport))
            return apart <= moment || (a.lastReport < dayStart && b.lastReport < dayStart && apart <= sameEvening)
        }
        var grouped: Set<String> = []
        if let groupSince {
            // Not heard since the open group alert began: still part of it.
            grouped.formUnion(silent.filter { heldSince($0) == nil && $0.lastReport <= groupSince.addingTimeInterval(moment) }.map(\.serial))
        }
        for p in silent where !grouped.contains(p.serial) && !hasOwn(p) {
            // Counts panels about to be silent too: their last reports may be some minutes apart.
            let same = panels.filter { quiet($0) >= window - moment && !hasOwn($0) && together(p, $0) }
            if same.count >= minGroup { grouped.formUnion(same.map(\.serial)) }
        }
        let half = max(minGroup, Int((Double(panels.count) * groupShare).rounded(.up)))
        let rest = silent.filter { !grouped.contains($0.serial) && !hasOwn($0) }
        if rest.count >= minGroup, groupSince != nil || silent.count >= half { grouped.formUnion(rest.map(\.serial)) }

        func minutes(_ since: Date) -> String { String(Int(max(0, now.timeIntervalSince(since)) / 60)) }
        func start(_ p: Panel) -> Date { p.lastReport >= dayStart ? p.lastReport : max(p.lastReport, daytimeSince ?? p.lastReport) }

        var out: [AlertKey: AlertEngine.Condition] = [:]
        let members = panels.filter { grouped.contains($0.serial) }
        if let first = members.map(start).min(), let lastHeard = members.map(\.lastReport).min() {
            let since = groupSince.map { max($0, lastHeard) } ?? first
            var params = ["count": String(members.count), "total": String(panels.count), "minutes": minutes(since)]
            if members.count < half { params["panels"] = members.map(\.label).sorted().joined(separator: " ") }
            out[groupKey] = .init(params: params, since: since)
        }
        for p in silent where !grouped.contains(p.serial) {
            let since = heldSince(p).map { max($0, p.lastReport) } ?? start(p)
            out[AlertKey(code, p.serial)] = .init(params: ["panel": p.label, "minutes": minutes(since)], since: since)
        }
        return out
    }

    /// Open alerts of this rule whose panels have all reported since it began (`open`: with their
    /// beginning). Holds at any hour, so an alert from the afternoon can end in the evening, while a
    /// panel that is still silent keeps its alert through the night.
    public static func recovered(code: String, panels: [Panel], open: [AlertKey: Date],
                                 silentAfter window: TimeInterval) -> Set<AlertKey> {
        let moment = min(sameMoment, window / 3)
        return Set(open.filter { key, since in
            guard key.code == code else { return false }
            // The stored beginning is in whole seconds.
            if let serial = key.device {
                return !panels.contains { $0.serial == serial && $0.lastReport < since.addingTimeInterval(1) }
            }
            return !panels.contains { $0.lastReport <= since.addingTimeInterval(moment) }
        }.keys)
    }
}
