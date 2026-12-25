import Foundation
import SunPulseKit
import SunPulseStore

/// What the collector needs from the gateway. `PVSClient` conforms; tests use a fake.
public protocol PVSSource: Sendable {
    func liveData() async throws -> LiveData?
    func meters() async throws -> [MeterReading]
    func inverters() async throws -> [InverterReading]
    func gateway() async throws -> GatewayInfo
    /// One light reachability request while the gateway is down (throws when unreachable).
    func probe() async throws
    /// One fresh login after an outage.
    func relogin() async throws
    /// HTTP requests sent so far (0 if not counted).
    func requestCount() async -> Int
    /// How long a query that stays 400 after a re-login is left alone (longer at night).
    func setQuietPeriod(_ seconds: TimeInterval) async
}

extension PVSSource {
    public func probe() async throws { _ = try await liveData() }
    public func relogin() async throws {}
    public func requestCount() async -> Int { 0 }
    public func setQuietPeriod(_ seconds: TimeInterval) async {}
}

extension PVSClient: PVSSource {
    public func requestCount() async -> Int { requestCount }
}

/// Health of the collector, served at /api/v1/status.
public struct CollectorStatus: Codable, Sendable, Equatable {
    public struct Task: Codable, Sendable, Equatable {
        public var lastSuccess: Int64?
        public var lastAttempt: Int64?
        public var lastError: String?
        public var consecutiveFailures: Int = 0
    }
    public var startedAt: Int64
    public var live = Task()
    public var devices = Task()
    public var gateway = Task()
    public var online: Bool { live.consecutiveFailures == 0 && live.lastSuccess != nil }

    /// Connection state machine (see `GatewayLink`).
    public struct Link: Codable, Sendable, Equatable {
        public var state: GatewayLink.State = .online
        /// When the outage started probing.
        public var since: Int64?
        /// Next probe / recovery step (epoch s).
        public var nextAt: Int64?
        /// Current probe interval before jitter (s).
        public var interval: Double?
        public var probes = 0
        public var cap: Double = GatewayLink.defaultCap
        /// Recovery rounds done (of `GatewayLink.roundsNeeded`).
        public var rounds = 0
    }
    public var link = Link()
    /// HTTP requests to the gateway since sunpulsed started (logins included).
    public var requests = 0

    /// sunpulsed version (from ./VERSION at build time).
    public var version: String { SunPulseVersion.version }
    /// Build number (CFBundleVersion) of the SunPulse.app this sunpulsed runs from; nil outside a
    /// bundle (swift run, tests). The app's post-update health check compares it with its own.
    public var build: String? = CollectorStatus.bundleBuild

    /// `…/SunPulse.app/Contents/Helpers/sunpulsed` → that app's `Contents/Info.plist` CFBundleVersion.
    public static let bundleBuild: String? = bundleBuild(executable: Bundle.main.executableURL)
    public static func bundleBuild(executable: URL?) -> String? {
        guard let exe = executable?.resolvingSymlinksInPath() else { return nil }
        let contents = exe.deletingLastPathComponent().deletingLastPathComponent()
        guard exe.deletingLastPathComponent().lastPathComponent == "Helpers", contents.lastPathComponent == "Contents",
              let info = NSDictionary(contentsOf: contents.appendingPathComponent("Info.plist")) else { return nil }
        return info["CFBundleVersion"] as? String
    }

    /// Last hourly summary / retention failure (nil once a run succeeds). Encoded only when set.
    public var maintenance: String?
    /// Why alerts cannot be read or recorded at all now (nil when they can). Encoded only when set.
    public var alertError: String?

    /// Mock gateway (development demo server). Encoded only when true; the app then shows a
    /// permanent "demo data" banner.
    public var demo = false

    enum CodingKeys: String, CodingKey { case startedAt, live, devices, gateway, online, version, build, demo, link, requests, maintenance, alertError }
    public init(startedAt: Int64) { self.startedAt = startedAt }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        startedAt = try c.decode(Int64.self, forKey: .startedAt)
        live = try c.decode(Task.self, forKey: .live)
        devices = try c.decode(Task.self, forKey: .devices)
        gateway = try c.decode(Task.self, forKey: .gateway)
        demo = try c.decodeIfPresent(Bool.self, forKey: .demo) ?? false
        link = try c.decodeIfPresent(Link.self, forKey: .link) ?? Link()
        requests = try c.decodeIfPresent(Int.self, forKey: .requests) ?? 0
        maintenance = try c.decodeIfPresent(String.self, forKey: .maintenance)
        alertError = try c.decodeIfPresent(String.self, forKey: .alertError)
        build = try c.decodeIfPresent(String.self, forKey: .build)
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(startedAt, forKey: .startedAt)
        try c.encode(live, forKey: .live)
        try c.encode(devices, forKey: .devices)
        try c.encode(gateway, forKey: .gateway)
        try c.encode(online, forKey: .online)
        try c.encode(version, forKey: .version)
        try c.encodeIfPresent(build, forKey: .build)
        if demo { try c.encode(true, forKey: .demo) }
        try c.encode(link, forKey: .link)
        try c.encode(requests, forKey: .requests)
        try c.encodeIfPresent(maintenance, forKey: .maintenance)
        try c.encodeIfPresent(alertError, forKey: .alertError)
    }
}

/// Polls the gateway on three cadences and writes to the database. Each poll is one method so it
/// can be tested without timers; `run()` schedules them with exponential backoff on failure.
public actor Collector {
    public enum Kind: Sendable { case live, devices, gateway }

    let source: PVSSource
    let db: SunPulseDatabase
    /// Current configuration; replaced in place when the settings table changes.
    public nonisolated var config: DaemonConfig { box.value }
    private nonisolated let box: ConfigBox
    let clock: @Sendable () -> Date
    var status: CollectorStatus
    private var lastCounters: EnergyCounters?

    /// Meter fields shown live but not stored (they never change between polls).
    public struct MeterExtras: Sendable, Equatable { public var ctScaleFactor: Double?; public var model: String }
    public private(set) var meterExtras: [String: MeterExtras] = [:]
    public private(set) var gatewaySerialMasked: String?

    /// "•••0799": serials leave the daemon masked to their last 4 characters.
    public static func mask(_ serial: String) -> String { "•••" + serial.suffix(4) }
    private var lastRetention = Date.distantPast
    private var lastCheckpoint = Date.distantPast
    var maintenanceError: String?
    /// Alert centre state: when each condition began, meter change times, hot-spot streaks.
    var alerts = AlertEngine()
    /// Rules that failed in the last round, and since when.
    var failedRules: [AlertRule.ID: Date] = [:]
    var meterChanged: [String: (signature: String, at: Date)] = [:]
    var meterKinds: [String: String] = [:]
    /// Meters whose readings have been seen changing since the start (the first poll proves nothing).
    var meterMoved: Set<String> = []
    /// Consecutive new reports above the hot-spot threshold: count, latest excess, when it began and
    /// the lowest output (kW) at which the panel was that hot.
    var hotStreak: [String: (count: Int, delta: Double, since: Date, kW: Double)] = [:]
    /// Panels whose latest compared report was below the hot-spot threshold: their output then.
    var hotCool: [String: Double] = [:]
    var lastMeasured: [String: Date] = [:]
    var lastAlertRun = Date.distantPast

    /// Raise `gateway.flash_wear` at or above this percent.
    public var flashWearThreshold: Double = 80

    /// Cuts the loops' waits short (the app's Retry button, via POST /api/v1/poll).
    private nonisolated let alarm = Alarm()
    /// The app's Retry / POST /api/v1/poll. Online: poll everything now. While probing: one probe
    /// now, at most once a minute, without resetting the probe backoff. Recovering: ignored.
    public nonisolated func pollNow() { Task { await self.manualPoll() } }

    /// Online / probing / recovering.
    public private(set) var link: GatewayLink
    /// The last live failure was a timeout (starts probing at once).
    private var lastTimedOut = false
    /// Told about every change of the link state and of failing alert rules (sunpulsed writes it to its log).
    var onLinkChange: (@Sendable (String) -> Void)?
    private var loggedState: GatewayLink.State = .online
    private var loggedHealthFields = false

    /// "uptime yes, cpu yes, ram yes, flash yes, flash wear no": which health fields the gateway gave.
    public static func healthFields(_ g: GatewayInfo) -> String {
        [("uptime", g.uptimeSeconds), ("cpu", g.cpuPercent), ("ram", g.ramPercent), ("flash", g.flashPercent),
         ("flash wear", g.flashWearPercent)].map { "\($0.0) \($0.1 == nil ? "no" : "yes")" }.joined(separator: ", ")
    }
    public func setLinkLogger(_ f: (@Sendable (String) -> Void)?) { onLinkChange = f }
    let random: @Sendable () -> Double

    public init(source: PVSSource, db: SunPulseDatabase, config: DaemonConfig,
                clock: @escaping @Sendable () -> Date = { Date() },
                random: @escaping @Sendable () -> Double = { Double.random(in: 0...1) }) {
        self.source = source; self.db = db; self.box = ConfigBox(config); self.clock = clock; self.random = random
        self.link = GatewayLink(cap: config.probeCap)
        self.status = CollectorStatus(startedAt: Int64(clock().timeIntervalSince1970))
        self.lastCounters = try? db.lastCounters()
    }

    public func currentStatus() -> CollectorStatus { status }
    /// New intervals / thresholds / rating take effect from the next poll.
    public func update(config: DaemonConfig) { box.value = config; link.cap = GatewayLink.clampCap(config.probeCap); syncLink() }
    /// Marks this collector as fed by a mock gateway (reported as `demo: true` in /status).
    public func markDemo() { status.demo = true }

    /// Latest meter readings from the device poll (every 5 minutes). The live poll takes grid power
    /// and the import / export counters from them instead of asking for the meters every time: the
    /// PVS6 itself refreshes meter data only about every 5 minutes.
    public private(set) var latestMeters: [MeterReading]?
    /// Device polls in a row whose meter list came back empty (the last readings are kept meanwhile).
    private var emptyMeterPolls = 0
    /// Empty answers bridged with the last readings; after that grid power is unknown again.
    static let maxEmptyMeterPolls = 3

    /// livedata (one request) + the latest meters (grid power on PV-only sites), live sample, energy
    /// counters. Meters are fetched here only until the device poll has supplied them.
    public func pollLive() async throws {
        let now = clock()
        let started = Date()
        let live = try await source.liveData()
        let meters: [MeterReading]
        if let m = latestMeters { meters = m } else { meters = try await source.meters(); latestMeters = meters }
        let latency = Int(Date().timeIntervalSince(started) * 1000)
        guard let power = Derivation.power(live: live, meters: meters, at: now) else {
            throw PVSError.unexpectedFormat("no PV power in livedata or production meter")
        }
        // A counter missing from this answer keeps its last known value: its energy is booked when it
        // is read again instead of being lost.
        let counters = Derivation.counters(live: live, meters: meters, at: now).continuing(lastCounters)
        // Sample and energy in one transaction; `lastCounters` moves only once both are stored.
        try db.recordLive(power, live: live, counters: counters, previous: lastCounters,
                          deviceTime: live?.time, latencyMs: latency)
        lastCounters = counters
    }

    /// Meter samples every cycle; inverter samples only when the device report changed.
    public func pollDevices() async throws {
        let now = clock()
        let meters = try await source.meters()
        // The gateway now and then answers the meter query with nothing (often around midnight or just
        // after a restart). That is no reading, not "no meters": keep the last ones for a few polls.
        if meters.isEmpty, latestMeters?.isEmpty == false, emptyMeterPolls < Self.maxEmptyMeterPolls {
            emptyMeterPolls += 1
        } else {
            latestMeters = meters
            if !meters.isEmpty { emptyMeterPolls = 0 }
        }
        try db.insertMeters(meters, at: now)
        if !meters.isEmpty {
            meterExtras = Dictionary(meters.map { ($0.serial, MeterExtras(ctScaleFactor: $0.ctScaleFactor, model: $0.model)) },
                                     uniquingKeysWith: { a, _ in a })
        }
        for m in meters {
            meterKinds[m.serial] = m.kind.rawValue
            let sig = [m.totalKW, m.importedKWh, m.exportedKWh, m.l1KW, m.l2KW, m.l1nVolts, m.frequencyHz].map { $0.map { String($0) } ?? "-" }.joined(separator: "|")
            if let last = meterChanged[m.serial], last.signature != sig { meterMoved.insert(m.serial) }
            if meterChanged[m.serial]?.signature != sig { meterChanged[m.serial] = (sig, now) }
        }
        await source.setQuietPeriod(Self.inverterQuietPeriod(now: now, config: config))
        let inverters = try await source.inverters()
        try db.insertInverters(inverters, at: now)
        // The samples are stored: a hot-spot check that fails is not a failed poll. The rule reads the
        // same data and reports it (`service.rule_failed`); what was hot before is no longer known.
        do { try trackHotspots(inverters, at: now) } catch { hotStreak = [:]; hotCool = [:] }
    }

    /// Quiet period for the inverter match: the usual 15 minutes by day; at night (sun below the
    /// apparent horizon) one hour, but never past sunrise (at least 15 minutes), so the panels'
    /// first morning reports are not missed. Polar night: one hour.
    public static func inverterQuietPeriod(now: Date, config: DaemonConfig) -> TimeInterval {
        let loc = config.location
        guard !SolarClock.isUp(at: now, latitude: loc.latitude, longitude: loc.longitude) else { return PVSClient.quietPeriod }
        let tz = config.resolvedTimeZone
        var rise = SolarClock.day(for: now, latitude: loc.latitude, longitude: loc.longitude, timeZone: tz).sunrise
        if rise.map({ $0 <= now }) ?? true {
            rise = SolarClock.day(for: now.addingTimeInterval(86_400), latitude: loc.latitude,
                                  longitude: loc.longitude, timeZone: tz).sunrise
        }
        guard let rise else { return PVSClient.nightQuietPeriod }
        return min(PVSClient.nightQuietPeriod, max(PVSClient.quietPeriod, rise.timeIntervalSince(now)))
    }

    /// Hot-spot streaks: a new reading counts when the panel's heat sink is `value` °C above the
    /// median of the panels facing the same way (at least 3 of them) in this report.
    func trackHotspots(_ inverters: [InverterReading], at now: Date) throws {
        let delta = config.rule(.panelHotspot).value ?? 8
        let keys = try PanelInventory.orientationKeys(db: db)
        var temps: [String: (c: Double, kW: Double)] = [:]
        for inv in inverters {
            guard let c = inv.heatsinkC else { continue }
            if let m = inv.measuredAt, lastMeasured[inv.serial] == m { continue } // same report as last time
            if let m = inv.measuredAt { lastMeasured[inv.serial] = m }
            temps[inv.serial] = (c, inv.acKW)
        }
        guard !temps.isEmpty else { return }
        var groups: [String: [Double]] = [:]
        for inv in inverters { if let c = inv.heatsinkC, let k = keys[inv.serial] { groups[k, default: []].append(c) } }
        for (serial, t) in temps {
            hotCool[serial] = nil
            guard let k = keys[serial], let g = groups[k], g.count >= 3, let med = PanelAnalysis.median(g) else {
                hotStreak[serial] = nil; continue
            }
            let d = t.c - med, last = hotStreak[serial]
            if d >= delta {
                hotStreak[serial] = ((last?.count ?? 0) + 1, d, last?.since ?? now, min(last?.kW ?? t.kW, t.kW))
            } else {
                hotStreak[serial] = nil
                hotCool[serial] = t.kW
            }
        }
    }

    public func pollGateway() async throws {
        let now = clock()
        let g = try await source.gateway()
        try db.insertGateway(g, at: now) // also the hourly health record
        gatewaySerialMasked = g.serial.map(Self.mask)
        if !loggedHealthFields {
            loggedHealthFields = true
            onLinkChange?("gateway health record: " + Self.healthFields(g))
        }
        if let wear = g.flashWearPercent, wear >= flashWearThreshold {
            try db.raiseAlert(AlertEvent(code: .gatewayFlashWear, level: .warning, deviceSerial: g.serial,
                                         params: ["percent": String(Int(wear))], raisedAt: now))
        }
    }

    /// Housekeeping, independent of whether the gateway answers: retention hourly (live 30 days,
    /// raw device samples 7 days) and a WAL checkpoint(TRUNCATE) daily.
    public func maintain() {
        let now = clock()
        if now.timeIntervalSince(lastRetention) >= 3600 {
            // Summarize finished days before their live samples age out. Retention never deletes the
            // live samples of a day without a summary, so a failed summary only delays their clean-up.
            var failed: String?
            do { try db.summarizeFinishedDays(now: now) } catch { failed = "summary: \(error)" }
            do { try db.summarizePanelSlots(now: now) } catch { failed = "panel slots: \(error)" }
            do { try db.applyRetention(now: now); lastRetention = now } catch { failed = "retention: \(error)" }
            status.maintenance = failed
            if let failed { maintenanceError = failed }
        }
        if now.timeIntervalSince(lastCheckpoint) >= 86_400 {
            do { try db.checkpoint(); lastCheckpoint = now } catch { maintenanceError = "\(error)" }
        }
    }

    /// Runs one poll and records the outcome. Returns the delay before the next attempt.
    @discardableResult
    public func tick(_ kind: Kind) async -> TimeInterval {
        let now = clock()
        let ts = Int64(now.timeIntervalSince1970)
        var task = self[kind]
        task.lastAttempt = ts
        do {
            switch kind {
            case .live: try await pollLive()
            case .devices: try await pollDevices()
            case .gateway: try await pollGateway()
            }
            task.lastSuccess = ts
            task.lastError = nil
            task.consecutiveFailures = 0
            self[kind] = task
            if kind == .live { try? db.resolveAlerts(code: .gatewayCertificate, at: now) }
        } catch {
            if case PVSError.certificateMismatch(let expected, let actual) = error {
                _ = try? db.raiseAlert(AlertEvent(code: .gatewayCertificate, level: .critical,
                                                  params: ["expected": String(expected.prefix(16)),
                                                           "actual": String(actual.prefix(16))], raisedAt: now))
            }
            task.lastError = "\(error)"
            task.consecutiveFailures += 1
            if kind == .live { lastTimedOut = Self.isTimeout(error) }
            self[kind] = task
        }
        // Alerts after every device / gateway poll, and at most every 30 s from the live loop.
        if kind != .live || now.timeIntervalSince(lastAlertRun) >= 30 { evaluateAlerts(now: now) }
        return Self.delay(interval: interval(kind), failures: task.consecutiveFailures)
    }

    static func isTimeout(_ error: Error) -> Bool {
        if let u = error as? URLError { return u.code == .timedOut }
        return (error as NSError).domain == NSURLErrorDomain && (error as NSError).code == NSURLErrorTimedOut
    }

    /// One scheduling step of a loop, with the connection state machine. Online this is `tick`;
    /// while the gateway is down only the live loop acts (one probe at a time) and the device /
    /// gateway loops send nothing. Returns the wait before the next step.
    @discardableResult
    public func step(_ kind: Kind) async -> TimeInterval {
        let wait = await stepBody(kind)
        status.requests = await source.requestCount()
        return wait
    }

    private func stepBody(_ kind: Kind) async -> TimeInterval {
        guard kind == .live else {
            guard link.state == .online else { return interval(kind) }
            return await tick(kind)
        }
        let now = clock()
        switch link.state {
        case .online:
            let wait = await tick(.live)
            if status.live.consecutiveFailures == 0 { link.liveSucceeded(); return wait }
            if link.liveFailed(now: now, timedOut: lastTimedOut, random: random()) {
                syncLink()
                evaluateAlerts(now: now)
                return link.wait(now: now) ?? wait
            }
            return wait
        case .probing, .recovering:
            switch link.due(now: now) {
            case .none: break
            case .probe:
                var ok = true
                do { try await source.probe() } catch { ok = false; status.live.lastError = "\(error)" }
                status.live.lastAttempt = Int64(now.timeIntervalSince1970)
                link.probeResult(ok: ok, now: clock(), random: random())
                syncLink()
                // Recovery is dated from the probe that answered.
                if ok { evaluateAlerts(now: now) }
            case .relogin:
                var ok = true
                do { try await source.relogin() } catch { ok = false; status.live.lastError = "\(error)" }
                link.reloginResult(ok: ok, now: clock(), random: random())
                syncLink()
                if !ok { evaluateAlerts(now: clock()) }
            case .round:
                await tick(.live)
                let ok = status.live.consecutiveFailures == 0
                let back = link.roundResult(ok: ok, now: clock(), random: random())
                syncLink()
                if back {
                    alarm.wakeAll() // device / gateway loops resume now
                    evaluateAlerts(now: clock()) // real data: the offline alert ends now
                }
            }
            return link.wait(now: clock()) ?? interval(.live)
        }
    }

    func manualPoll() {
        switch link.state {
        case .online: alarm.wakeAll()
        case .probing: if link.manualRetry(now: clock()) { syncLink(); alarm.wakeAll() }
        case .recovering: break
        }
    }

    func syncLink() {
        if link.state != loggedState {
            let probes = link.probes
            let detail = link.state == .probing ? " (next probe in \(Int(link.interval)) s)" : ""
            onLinkChange?("gateway link \(loggedState.rawValue) → \(link.state.rawValue)\(detail); probes so far \(probes)")
            loggedState = link.state
        }
        status.link = CollectorStatus.Link(state: link.state, since: link.since.map { Int64($0.timeIntervalSince1970) },
                                           nextAt: link.nextAt.map { Int64($0.timeIntervalSince1970) },
                                           interval: link.interval > 0 ? link.interval : nil, probes: link.probes,
                                           cap: link.cap, rounds: link.roundsDone)
    }

    /// interval × 2^failures, capped at 5 minutes (or the interval, if longer).
    public static func delay(interval: TimeInterval, failures: Int) -> TimeInterval {
        guard failures > 0 else { return interval }
        let backoff = interval * pow(2, Double(min(failures, 10)))
        return min(backoff, max(300, interval))
    }

    func interval(_ kind: Kind) -> TimeInterval {
        switch kind {
        case .live: config.liveInterval
        case .devices: config.deviceInterval
        case .gateway: config.gatewayInterval
        }
    }

    private subscript(kind: Kind) -> CollectorStatus.Task {
        get { switch kind { case .live: status.live; case .devices: status.devices; case .gateway: status.gateway } }
        set { switch kind { case .live: status.live = newValue; case .devices: status.devices = newValue
                            case .gateway: status.gateway = newValue } }
    }

    /// Runs the three poll loops plus housekeeping until cancelled. Each loop awaits its poll before
    /// sleeping, so a slow gateway never stacks polls; `PVSClient` also serialises the HTTP requests
    /// of all loops (at most one in flight).
    public func run() async {
        await withTaskGroup(of: Void.self) { group in
            for kind in [Kind.live, .devices, .gateway] {
                group.addTask {
                    while !Task.isCancelled {
                        let wait = await self.step(kind)
                        await self.alarm.sleep(wait)
                    }
                }
            }
            group.addTask {
                // Alert rules also run while every poll is waiting out a long back-off.
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 30 * 1_000_000_000)
                    await self.evaluateAlerts(now: self.clock())
                }
            }
            group.addTask {
                while !Task.isCancelled {
                    await self.maintain()
                    try? await Task.sleep(nanoseconds: 600 * 1_000_000_000)
                }
            }
        }
    }
}

/// A sleep that `wakeAll()` ends early.
final class Alarm: @unchecked Sendable {
    private let lock = NSLock()
    private var waiters: [UUID: CheckedContinuation<Void, Never>] = [:]

    func sleep(_ seconds: TimeInterval) async {
        let id = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                lock.lock(); waiters[id] = c; lock.unlock()
                Task { [weak self] in
                    try? await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000))
                    self?.fire(id)
                }
            }
        } onCancel: { fire(id) }
    }

    func wakeAll() {
        lock.lock(); let all = Array(waiters.values); waiters.removeAll(); lock.unlock()
        all.forEach { $0.resume() }
    }

    private func fire(_ id: UUID) {
        lock.lock(); let c = waiters.removeValue(forKey: id); lock.unlock()
        c?.resume()
    }
}

/// Lock-protected config so the API (other threads) and the collector read the same, current value.
final class ConfigBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _value: DaemonConfig
    init(_ v: DaemonConfig) { _value = v }
    var value: DaemonConfig {
        get { lock.withLock { _value } }
        set { lock.withLock { _value = newValue } }
    }
}
