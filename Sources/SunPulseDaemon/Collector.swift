import Foundation
import SunPulseKit
import SunPulseStore

/// What the collector needs from the gateway. `PVSClient` conforms; tests use a fake.
public protocol PVSSource: Sendable {
    func liveData() async throws -> LiveData?
    func meters() async throws -> [MeterReading]
    func inverters() async throws -> [InverterReading]
    func gateway() async throws -> GatewayInfo
}

extension PVSClient: PVSSource {}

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

    /// sunpulsed version (from ./VERSION at build time).
    public var version: String { SunPulseVersion.version }

    /// Mock gateway (development demo server). Encoded only when true; the app then shows a
    /// permanent "demo data" banner.
    public var demo = false

    enum CodingKeys: String, CodingKey { case startedAt, live, devices, gateway, online, version, demo }
    public init(startedAt: Int64) { self.startedAt = startedAt }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        startedAt = try c.decode(Int64.self, forKey: .startedAt)
        live = try c.decode(Task.self, forKey: .live)
        devices = try c.decode(Task.self, forKey: .devices)
        gateway = try c.decode(Task.self, forKey: .gateway)
        demo = try c.decodeIfPresent(Bool.self, forKey: .demo) ?? false
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(startedAt, forKey: .startedAt)
        try c.encode(live, forKey: .live)
        try c.encode(devices, forKey: .devices)
        try c.encode(gateway, forKey: .gateway)
        try c.encode(online, forKey: .online)
        try c.encode(version, forKey: .version)
        if demo { try c.encode(true, forKey: .demo) }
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
    var meterChanged: [String: (signature: String, at: Date)] = [:]
    var meterKinds: [String: String] = [:]
    var hotStreak: [String: (count: Int, delta: Double)] = [:]
    var lastMeasured: [String: Date] = [:]
    var lastAlertRun = Date.distantPast

    /// Raise `gateway.flash_wear` at or above this percent.
    public var flashWearThreshold: Double = 80

    /// Cuts the loops' waits short (the app's Retry button, via POST /api/v1/poll).
    private nonisolated let alarm = Alarm()
    /// Poll everything now instead of after the current (back-off) wait.
    public nonisolated func pollNow() { alarm.wakeAll() }

    public init(source: PVSSource, db: SunPulseDatabase, config: DaemonConfig,
                clock: @escaping @Sendable () -> Date = { Date() }) {
        self.source = source; self.db = db; self.box = ConfigBox(config); self.clock = clock
        self.status = CollectorStatus(startedAt: Int64(clock().timeIntervalSince1970))
        self.lastCounters = try? db.lastCounters()
    }

    public func currentStatus() -> CollectorStatus { status }
    /// New intervals / thresholds / rating take effect from the next poll.
    public func update(config: DaemonConfig) { box.value = config }
    /// Marks this collector as fed by a mock gateway (reported as `demo: true` in /status).
    public func markDemo() { status.demo = true }

    /// livedata + meters (meters supply grid power on PV-only sites), live sample, energy counters.
    public func pollLive() async throws {
        let now = clock()
        let started = Date()
        let live = try await source.liveData()
        let meters = try await source.meters()
        let latency = Int(Date().timeIntervalSince(started) * 1000)
        guard let power = Derivation.power(live: live, meters: meters, at: now) else {
            throw PVSError.unexpectedFormat("no PV power in livedata or production meter")
        }
        let counters = Derivation.counters(live: live, meters: meters, at: now)
        try db.insertLive(power, live: live, counters: counters, deviceTime: live?.time, latencyMs: latency)
        if let prev = lastCounters { try db.addEnergy(from: prev, to: counters) }
        lastCounters = counters
    }

    /// Meter samples every cycle; inverter samples only when the device report changed.
    public func pollDevices() async throws {
        let now = clock()
        let meters = try await source.meters()
        try db.insertMeters(meters, at: now)
        meterExtras = Dictionary(meters.map { ($0.serial, MeterExtras(ctScaleFactor: $0.ctScaleFactor, model: $0.model)) },
                                 uniquingKeysWith: { a, _ in a })
        for m in meters {
            meterKinds[m.serial] = m.kind.rawValue
            let sig = [m.totalKW, m.importedKWh, m.exportedKWh, m.l1KW, m.l2KW, m.l1nVolts, m.frequencyHz].map { $0.map { String($0) } ?? "-" }.joined(separator: "|")
            if meterChanged[m.serial]?.signature != sig { meterChanged[m.serial] = (sig, now) }
        }
        let inverters = try await source.inverters()
        try db.insertInverters(inverters, at: now)
        try trackHotspots(inverters)
    }

    /// Hot-spot streaks: a new reading counts when the panel's heat sink is `value` °C above the
    /// median of the panels facing the same way (at least 3 of them) in this report.
    func trackHotspots(_ inverters: [InverterReading]) throws {
        let delta = config.rule(.panelHotspot).value ?? 8
        let keys = try PanelInventory.orientationKeys(db: db)
        var temps: [String: Double] = [:]
        for inv in inverters {
            guard let c = inv.heatsinkC else { continue }
            if let m = inv.measuredAt, lastMeasured[inv.serial] == m { continue } // same report as last time
            if let m = inv.measuredAt { lastMeasured[inv.serial] = m }
            temps[inv.serial] = c
        }
        guard !temps.isEmpty else { return }
        var groups: [String: [Double]] = [:]
        for inv in inverters { if let c = inv.heatsinkC, let k = keys[inv.serial] { groups[k, default: []].append(c) } }
        for (serial, c) in temps {
            guard let k = keys[serial], let g = groups[k], g.count >= 3, let med = PanelAnalysis.median(g) else {
                hotStreak[serial] = nil; continue
            }
            let d = c - med
            hotStreak[serial] = d >= delta ? ((hotStreak[serial]?.count ?? 0) + 1, d) : nil
        }
    }

    public func pollGateway() async throws {
        let now = clock()
        let g = try await source.gateway()
        try db.insertGateway(g, at: now)
        gatewaySerialMasked = g.serial.map(Self.mask)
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
            // Summarize finished days before their live samples age out.
            do { try db.summarizeFinishedDays(now: now) } catch { maintenanceError = "\(error)" }
            do { try db.applyRetention(now: now); lastRetention = now } catch { maintenanceError = "\(error)" }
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
            self[kind] = task
        }
        // Alerts after every device / gateway poll, and at most every 30 s from the live loop.
        if kind != .live || now.timeIntervalSince(lastAlertRun) >= 30 { evaluateAlerts(now: now) }
        return Self.delay(interval: interval(kind), failures: task.consecutiveFailures)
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
                        let wait = await self.tick(kind)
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
