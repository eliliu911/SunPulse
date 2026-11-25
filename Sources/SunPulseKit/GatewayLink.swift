import Foundation

/// How sunpulsed talks to a gateway that stopped answering. The PVS6 is a small box (CPU often
/// 50–66 %, flash ~73 %) whose web service can hang or restart; a client firing requests at it,
/// logging in again and again, only adds load while it struggles or boots.
///
/// - online: normal polling (live every 20 s, devices every 5 minutes, gateway info hourly).
/// - probing: after 2 failed live rounds in a row (or one timeout) all regular polling stops, and
///   nothing logs in; one light read-only request at a time, 2 → 4 → 5 minutes (the cap, 2–5 min),
///   ±10 % jitter.
/// - recovering: a probe answered. Wait 60 s, log in once, then a live round; real data back →
///   online at once (any successful data poll counts as online). A failure → probing again,
///   starting at 4 minutes.
///
/// Pure state: the collector asks `due(now:)` what to do and reports each result.
public struct GatewayLink: Sendable, Equatable {
    public enum State: String, Sendable, Codable { case online, probing, recovering }
    public enum Action: Sendable, Equatable { case none, probe, relogin, round }

    public static let firstProbe: TimeInterval = 120
    public static let defaultCap: TimeInterval = 300
    public static let capRange: ClosedRange<TimeInterval> = 120...300
    /// Wait after the first answer before logging in (the gateway is often still starting services).
    public static let settle: TimeInterval = 60
    public static let roundInterval: TimeInterval = 30
    /// Successful live rounds that end recovery: the first real data means the gateway is back.
    public static let roundsNeeded = 1
    /// Failed live rounds in a row that start probing (a timeout starts it at once).
    public static let failuresToProbe = 2
    /// Manual "retry" / POST /poll while probing: at most one probe per minute.
    public static let manualSpacing: TimeInterval = 60
    public static let jitter = 0.1

    public private(set) var state: State = .online
    /// When the next probe / recovery step is due (nil while online).
    public private(set) var nextAt: Date?
    /// Probe interval before jitter (0 while online).
    public private(set) var interval: TimeInterval = 0
    /// When the current outage began probing / recovering (for the UI).
    public private(set) var since: Date?
    public private(set) var liveFailures = 0
    public private(set) var roundsDone = 0
    public private(set) var probes = 0
    private var step = 0
    private var loggedIn = false
    private var lastManual: Date?
    public var cap: TimeInterval

    public init(cap: TimeInterval = GatewayLink.defaultCap) { self.cap = Self.clampCap(cap) }

    public static func clampCap(_ c: TimeInterval) -> TimeInterval { min(max(c, capRange.lowerBound), capRange.upperBound) }

    /// Probe intervals without jitter: 120, 240, 480 … capped (default cap: 120, 240, 300, 300 …).
    public static func interval(step: Int, cap: TimeInterval) -> TimeInterval {
        min(firstProbe * pow(2, Double(min(step, 10))), clampCap(cap))
    }

    /// `random` in 0…1 → a factor in [0.9, 1.1].
    public static func jittered(_ t: TimeInterval, random: Double) -> TimeInterval {
        t * (1 + jitter * (2 * min(max(random, 0), 1) - 1))
    }

    // MARK: Normal polling

    public mutating func liveSucceeded() {
        if state == .online { liveFailures = 0 }
    }

    /// A failed live round while online. Returns true when probing starts.
    @discardableResult
    public mutating func liveFailed(now: Date, timedOut: Bool, random: Double) -> Bool {
        guard state == .online else { return false }
        liveFailures += 1
        guard timedOut || liveFailures >= Self.failuresToProbe else { return false }
        since = now
        startProbing(step: 0, now: now, random: random)
        return true
    }

    private mutating func startProbing(step s: Int, now: Date, random: Double) {
        state = .probing
        step = s
        interval = Self.interval(step: s, cap: cap)
        nextAt = now.addingTimeInterval(Self.jittered(interval, random: random))
        roundsDone = 0
        loggedIn = false
    }

    // MARK: Scheduler

    public func due(now: Date) -> Action {
        guard let nextAt, now >= nextAt else { return .none }
        switch state {
        case .online: return .none
        case .probing: return .probe
        case .recovering: return loggedIn ? .round : .relogin
        }
    }

    /// Seconds until something is due (nil while online).
    public func wait(now: Date) -> TimeInterval? { nextAt.map { max(0, $0.timeIntervalSince(now)) } }

    public mutating func probeResult(ok: Bool, now: Date, random: Double) {
        guard state == .probing else { return }
        probes += 1
        if ok {
            state = .recovering
            interval = 0
            nextAt = now.addingTimeInterval(Self.settle)
            loggedIn = false
            roundsDone = 0
        } else {
            startProbing(step: step + 1, now: now, random: random)
        }
    }

    public mutating func reloginResult(ok: Bool, now: Date, random: Double) {
        guard state == .recovering else { return }
        if ok {
            loggedIn = true
            nextAt = now // first round straight after the login
        } else {
            startProbing(step: 1, now: now, random: random)
        }
    }

    /// One recovery round (a live poll). Returns true when back online.
    @discardableResult
    public mutating func roundResult(ok: Bool, now: Date, random: Double) -> Bool {
        guard state == .recovering else { return false }
        guard ok else { startProbing(step: 1, now: now, random: random); return false }
        roundsDone += 1
        if roundsDone >= Self.roundsNeeded {
            state = .online
            nextAt = nil
            interval = 0
            since = nil
            liveFailures = 0
            step = 0
            return true
        }
        nextAt = now.addingTimeInterval(Self.roundInterval)
        return false
    }

    /// Manual retry. While probing: one probe now, at most once a minute. Returns true if it was
    /// scheduled; online polling simply runs now (handled by the caller); recovering ignores it.
    public mutating func manualRetry(now: Date) -> Bool {
        guard state == .probing else { return false }
        if let l = lastManual, now.timeIntervalSince(l) < Self.manualSpacing { return false }
        lastManual = now
        nextAt = min(nextAt ?? now, now)
        return true
    }

    /// The gateway counts as unreachable (for the offline alert) while probing.
    public var unreachable: Bool { state == .probing }
}
