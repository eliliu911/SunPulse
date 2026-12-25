import Foundation

/// Life of an alert: pending (condition seen, not yet long enough — only rules with an early stage
/// show it) → active → acknowledged → resolved.
public enum AlertStatus: String, Sendable, Codable, CaseIterable {
    case pending, active, acknowledged, resolved
}

/// One alert subject: a code and the device it is about (nil = the site / gateway).
public struct AlertKey: Hashable, Sendable, CustomStringConvertible {
    public var code: String
    public var device: String?
    public init(_ code: String, _ device: String? = nil) { self.code = code; self.device = device }
    public var description: String { device.map { "\(code)@\($0)" } ?? code }
}

/// Pure decision logic of the alert centre: given what each rule observes now and which alerts are
/// open, says what to open, escalate, update and resolve. No clock, no database — the daemon (and
/// the app, for service.stopped) feed it and apply the actions, so it is tested in isolation.
public struct AlertEngine: Sendable {
    /// A stage of a rule: once the condition has held `after` seconds the alert has this level and status.
    public struct Stage: Sendable, Equatable {
        public var after: TimeInterval
        public var level: AlertEvent.Level
        public var status: AlertStatus
        public init(after: TimeInterval, level: AlertEvent.Level, status: AlertStatus = .active) {
            self.after = after; self.level = level; self.status = status
        }
    }

    /// One rule's observation this round.
    public struct Evaluation: Sendable {
        public var code: String
        /// Stages by increasing `after`; empty = the rule is switched off (its open alerts resolve).
        public var stages: [Stage]
        /// false = the rule cannot be judged now (night for panel rules): nothing new opens, and its
        /// open alerts stay as they are, except `recovered`. Not knowing is not recovery.
        public var judged: Bool
        /// Subjects whose condition holds now, with the parameters to show. `since` (optional)
        /// says when it began, if the observer knows better than "first seen" (e.g. last contact).
        public var conditions: [AlertKey: Condition]
        /// Subjects nothing can be said about although the rule is judged (e.g. the output of a panel
        /// that does not report): their open alerts stay as they are too.
        public var unknown: Set<AlertKey> = []
        /// Subjects with proof of recovery that counts even while the rule is not judged (e.g. a
        /// silent panel that reported again in the evening).
        public var recovered: Set<AlertKey> = []
        /// Hangs under an open gateway.offline alert.
        public var dependsOnGateway: Bool
        /// Resolve as soon as the condition stops, without the recovery debounce (the observer
        /// already has proof of recovery, e.g. real data from the gateway).
        public var resolvesAtOnce: Bool
        public init(code: String, stages: [Stage], judged: Bool = true, conditions: [AlertKey: Condition] = [:],
                    dependsOnGateway: Bool = false, resolvesAtOnce: Bool = false) {
            self.code = code; self.stages = stages; self.judged = judged; self.conditions = conditions
            self.dependsOnGateway = dependsOnGateway; self.resolvesAtOnce = resolvesAtOnce
        }
    }

    public struct Condition: Sendable, Equatable {
        public var params: [String: String]
        public var since: Date?
        public init(params: [String: String] = [:], since: Date? = nil) { self.params = params; self.since = since }
    }

    /// An alert that is not resolved yet, as stored.
    public struct Open: Sendable, Equatable {
        public var id: Int64
        public var key: AlertKey
        public var level: AlertEvent.Level
        public var status: AlertStatus
        public var params: [String: String]
        public var startedAt: Date
        public var clearingSince: Date?
        public var parentID: Int64?
        public init(id: Int64, key: AlertKey, level: AlertEvent.Level, status: AlertStatus, params: [String: String] = [:],
                    startedAt: Date, clearingSince: Date? = nil, parentID: Int64? = nil) {
            self.id = id; self.key = key; self.level = level; self.status = status; self.params = params
            self.startedAt = startedAt; self.clearingSince = clearingSince; self.parentID = parentID
        }
    }

    public enum Action: Sendable, Equatable {
        /// New alert; `startedAt` is when the condition began.
        case open(key: AlertKey, level: AlertEvent.Level, status: AlertStatus, params: [String: String], startedAt: Date, parentID: Int64?)
        /// Next stage (e.g. pending warning → active critical); clears an acknowledgement.
        case escalate(id: Int64, level: AlertEvent.Level, status: AlertStatus)
        case update(id: Int64, params: [String: String])
        /// The condition stopped; recovery has to hold for the debounce.
        case startClearing(id: Int64, at: Date)
        /// It came back before the debounce ran out.
        case cancelClearing(id: Int64)
        /// `at` = when it recovered.
        case resolve(id: Int64, at: Date)
        /// Hang under another outage, or (nil) stand on its own.
        case attach(id: Int64, parentID: Int64?)
    }

    public var recoveryDebounce: TimeInterval
    /// When each subject's condition was first seen (in memory; open alerts carry their own start).
    public private(set) var since: [AlertKey: Date] = [:]
    /// Alerts that appeared during an outage and still hold after it: since when there is no outage.
    private var outageOver: [Int64: Date] = [:]

    public init(recoveryDebounce: TimeInterval = AlertRule.recoveryDebounce) { self.recoveryDebounce = recoveryDebounce }

    static func rank(_ l: AlertEvent.Level) -> Int { l == .critical ? 2 : l == .warning ? 1 : 0 }
    static func rank(_ s: AlertStatus) -> Int { s == .pending ? 0 : 1 }

    /// The parent for dependent alerts: an open (not pending-cleared) gateway.offline.
    static let parentCode = AlertRule.ID.gatewayOffline.rawValue
    /// `parentID` of a dependent opened in the same batch as its parent: whoever applies the
    /// actions substitutes the id the gateway.offline alert just got.
    public static let newParent: Int64 = 0

    public mutating func evaluate(_ evaluations: [Evaluation], open: [Open], now: Date) -> [Action] {
        var actions: [Action] = []
        var openByKey: [AlertKey: Open] = [:]
        for o in open where o.status != .resolved { openByKey[o.key] = o }
        var parent = open.first { $0.key.code == Self.parentCode && $0.status != .resolved && $0.clearingSince == nil }?.id

        // The gateway first, so dependents opened in the same round find their parent.
        let ordered = evaluations.sorted { ($0.code == Self.parentCode ? 0 : 1) < ($1.code == Self.parentCode ? 0 : 1) }
        for e in ordered {
            let enabled = !e.stages.isEmpty
            let stages = e.stages.sorted { $0.after < $1.after }
            // Subjects of this rule that are open or observed.
            var keys = Set(openByKey.keys.filter { $0.code == e.code })
            keys.formUnion(since.keys.filter { $0.code == e.code })
            if enabled && e.judged { keys.formUnion(e.conditions.keys) }

            for key in keys.sorted(by: { $0.description < $1.description }) {
                let existing = openByKey[key]
                guard enabled, e.judged, let cond = e.conditions[key] else {
                    since[key] = nil
                    guard let o = existing else { continue }
                    let known = !enabled || (e.judged ? !e.unknown.contains(key) : e.recovered.contains(key))
                    if !known {
                        if o.parentID != nil, parent == nil {
                            // The outage it appeared in is over and explains it. A fault of its own is
                            // raised again, on its own, once it can be judged.
                            actions.append(.resolve(id: o.id, at: now))
                        } else if o.clearingSince != nil {
                            actions.append(.cancelClearing(id: o.id)) // recovery could not be confirmed
                        }
                        continue
                    }
                    if !enabled || o.status == .pending || e.resolvesAtOnce {
                        // Switched off, or never became an alert: no debounce.
                        actions.append(.resolve(id: o.id, at: o.clearingSince ?? now))
                        if o.id == parent { parent = nil }
                    } else if let c = o.clearingSince {
                        if now.timeIntervalSince(c) >= recoveryDebounce {
                            actions.append(.resolve(id: o.id, at: c))
                            if o.id == parent { parent = nil }
                        }
                    } else {
                        actions.append(.startClearing(id: o.id, at: now))
                        if o.id == parent { parent = nil }
                    }
                    continue
                }

                let start = cond.since ?? existing?.startedAt ?? since[key] ?? now
                since[key] = start
                let held = now.timeIntervalSince(start)
                let stage = stages.last { held >= $0.after }

                if let o = existing {
                    if o.clearingSince != nil { actions.append(.cancelClearing(id: o.id)) }
                    if let s = stage, Self.rank(s.level) > Self.rank(o.level) || Self.rank(s.status) > Self.rank(o.status) {
                        actions.append(.escalate(id: o.id, level: s.level, status: s.status))
                    }
                    if o.params != cond.params { actions.append(.update(id: o.id, params: cond.params)) }
                    // Only alerts that appeared during an outage hang under it; a fault from before
                    // the outage stays on its own.
                    if o.parentID != nil {
                        if let p = parent {
                            outageOver[o.id] = nil
                            if o.parentID != p { actions.append(.attach(id: o.id, parentID: p)) } // the next outage
                        } else {
                            let over = outageOver[o.id] ?? now
                            outageOver[o.id] = over
                            // Still there the rule's time after the outage: a fault of its own.
                            if now.timeIntervalSince(over) >= (stages.first { $0.status == .active }?.after ?? 0) {
                                actions.append(.attach(id: o.id, parentID: nil))
                                outageOver[o.id] = nil
                            }
                        }
                    }
                } else if let s = stage {
                    actions.append(.open(key: key, level: s.level, status: s.status, params: cond.params, startedAt: start,
                                         parentID: e.dependsOnGateway ? parent : nil))
                    if key.code == Self.parentCode { parent = Self.newParent }
                }
            }
        }
        let ids = Set(open.map(\.id))
        outageOver = outageOver.filter { ids.contains($0.key) }
        return actions
    }
}

/// Mute choices on the alerts page.
public enum AlertMute: String, Sendable, Codable, CaseIterable {
    case hour, today, untilRecovery = "recovery"

    /// Until when reminders stop; nil = until the alert resolves.
    public func until(now: Date, timeZone: TimeZone) -> Date? {
        switch self {
        case .hour: return now.addingTimeInterval(3600)
        case .today:
            var cal = Calendar(identifier: .gregorian); cal.timeZone = timeZone
            return cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: now))
        case .untilRecovery: return nil
        }
    }
}
