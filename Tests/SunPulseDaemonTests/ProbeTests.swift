import XCTest
@testable import SunPulseKit
import SunPulseStore
@testable import SunPulseDaemon

/// The collector's loops under a simulated clock: `old` = the 0.9.0 scheduling (`tick` with
/// per-loop exponential backoff), `new` = `step` with the probe state machine.
extension CollectorTests {
    struct Sim {
        var requestsByMinute: [Int] = []
        var probeTimes: [TimeInterval] = []
    }

    /// Runs the three poll loops plus the 30 s alert evaluation from `start` for `seconds`.
    /// `change(t)` runs before each event (t = seconds since start) to flip the fake gateway.
    func simulate(_ c: Collector, _ src: FakeSource, _ clock: TestClock, seconds: TimeInterval, new: Bool,
                  change: (TimeInterval) -> Void = { _ in }) async -> Sim {
        let start = clock.date
        var due: [Int: TimeInterval] = [0: 0, 1: 0, 2: 0, 3: 30] // live, devices, gateway, alerts
        var sim = Sim()
        var lastProbes = src.lock.withLock { src.probes }
        while true {
            let (k, t) = due.min { $0.value < $1.value || ($0.value == $1.value && $0.key < $1.key) }!
            if t > seconds { break }
            clock.advance(start.addingTimeInterval(t).timeIntervalSince(clock.date))
            change(t)
            let before = src.lock.withLock { src.requests }
            var wait: TimeInterval
            switch k {
            case 3: await c.evaluateAlerts(now: clock.date); wait = 30
            default:
                let kind: Collector.Kind = k == 0 ? .live : k == 1 ? .devices : .gateway
                wait = new ? await c.step(kind) : await c.tick(kind)
            }
            let sent = src.lock.withLock { src.requests } - before
            let minute = Int(t / 60)
            while sim.requestsByMinute.count <= minute { sim.requestsByMinute.append(0) }
            sim.requestsByMinute[minute] += sent
            let p = src.lock.withLock { src.probes }
            if p > lastProbes { sim.probeTimes.append(t); lastProbes = p }
            due[k] = t + max(wait, 0.5)
        }
        return sim
    }

    func makeSeeded() throws -> (Collector, FakeSource, SunPulseDatabase, TestClock) {
        let src = FakeSource(), clock = TestClock()
        let db = try SunPulseDatabase.inMemory(timeZone: TimeZone(identifier: "America/Los_Angeles")!)
        var config = DaemonConfig(host: "https://pvs.test")
        config.latitude = 34.05; config.longitude = -118.24; config.timeZone = "America/Los_Angeles"
        let c = Collector(source: src, db: db, config: config, clock: { clock.date }, random: { 0.5 })
        return (c, src, db, clock)
    }

    /// Request rate while the gateway is unreachable for 30 minutes (timeouts), before and after.
    func testRequestRateWhileUnreachableBeforeAndAfter() async throws {
        var rows: [String] = []
        var totals: [Int] = []
        for new in [false, true] {
            let (c, src, _, clock) = try makeSeeded()
            let sim = await simulate(c, src, clock, seconds: 40 * 60, new: new) { t in
                src.lock.withLock { src.timeout = t >= 600 } // down from minute 10 to the end
            }
            let down = Array(sim.requestsByMinute[10..<40])
            totals.append(down.reduce(0, +))
            rows.append("\(new ? "new" : "old"): online/min=\(sim.requestsByMinute[2..<9].reduce(0, +) / 7) " +
                        "down first5=\(down.prefix(5).reduce(0, +)) total30=\(down.reduce(0, +)) " +
                        "steady/min=\(Double(down.suffix(15).reduce(0, +)) / 15)")
            if new {
                // Probes only: 2 minutes, 4 minutes, then every 5 minutes, one request each.
                let gaps = zip(sim.probeTimes.dropFirst(), sim.probeTimes).map { $0 - $1 }
                XCTAssertEqual(Array(gaps.prefix(4)), [240, 300, 300, 300])
                let status = await c.currentStatus()
                XCTAssertEqual(status.link.state, .probing)
                XCTAssertEqual(status.link.interval, 300)
                // Online with the 0.11.4 defaults: about 3–4 requests a minute (live 3, devices 0.4).
                let online = Double(sim.requestsByMinute[2..<9].reduce(0, +)) / 7
                XCTAssertLessThanOrEqual(online, 4)
                XCTAssertGreaterThanOrEqual(online, 3)
                XCTAssertGreaterThan(status.requests, 0)
            }
        }
        print("REQUEST-RATE " + rows.joined(separator: " | "))
        XCTAssertLessThan(totals[1], totals[0])
        XCTAssertLessThanOrEqual(totals[1], 8) // ≈ 1 every 5 minutes after the first two
    }

    /// Down at minute 2, back at minute 25: no device / gateway polls while probing, one probe,
    /// 60 s settle, one login, one round of real data → online, then normal polling.
    func testRecoveryObservationThenNormalPolling() async throws {
        let (c, src, db, clock) = try makeSeeded()
        let start = clock.date
        var probeOKAt: TimeInterval?
        _ = await simulate(c, src, clock, seconds: 40 * 60, new: true) { t in
            src.lock.withLock { src.timeout = t >= 120 && t < 1500 }
        }
        let status = await c.currentStatus()
        XCTAssertEqual(status.link.state, .online)
        XCTAssertEqual(src.lock.withLock { src.logins }, 1)
        // The offline alert: critical (> 15 min), resolved when real data came back (probe + 60 s).
        let alert = try XCTUnwrap(db.alerts().first { $0.code == "gateway.offline" })
        XCTAssertEqual(alert.status, "resolved")
        XCTAssertEqual(alert.level, "critical")
        let resolved = TimeInterval(try XCTUnwrap(alert.resolvedAt)) - start.timeIntervalSince1970
        probeOKAt = resolved
        // The first probe after 1500 s (probes are 300 s apart by then), then the 60 s settle.
        XCTAssertGreaterThanOrEqual(probeOKAt!, 1500 + 60)
        XCTAssertLessThan(probeOKAt!, 1500 + 301 + 61)
        // Started from the last successful live poll (before t = 120).
        let startedAt = TimeInterval(try XCTUnwrap(alert.startedAt)) - start.timeIntervalSince1970
        XCTAssertLessThan(startedAt, 120)
        XCTAssertGreaterThanOrEqual(startedAt, 100) // live polls every 20 s
        // No live samples between the outage and the recovery rounds (the gap stays a gap).
        let gap = try db.powerHistory(from: start.addingTimeInterval(125), to: start.addingTimeInterval(resolved - 5), step: 10)
        XCTAssertTrue(gap.isEmpty, "\(gap.count) samples inside the outage")
        XCTAssertFalse(try db.powerHistory(from: start.addingTimeInterval(resolved), to: clock.date, step: 10).isEmpty)
    }

    /// 25 Nov 2026: the gateway hung for hours, answered for about two minutes, then hung again.
    /// The short recovery must end the first alert (real data came in), and the second outage
    /// must be a new alert counted from its own last contact — not "offline since this morning".
    /// While data is coming in the link is online, never "offline with fresh data".
    func testShortRecoveryEndsAlertAndNewOutageStartsOver() async throws {
        let (c, src, db, clock) = try makeSeeded()
        let start = clock.date
        // Down 2–30 min, up 30–40 min (probes are 5 minutes apart), down again from 40 min.
        _ = await simulate(c, src, clock, seconds: 70 * 60, new: true) { t in
            src.lock.withLock { src.timeout = (t >= 120 && t < 1800) || t >= 2400 }
        }
        let alerts = try db.alerts().filter { $0.code == "gateway.offline" }.sorted { $0.id < $1.id }
        XCTAssertEqual(alerts.count, 2, "\(alerts.map { ($0.status, $0.startedAt ?? 0) })")
        let first = try XCTUnwrap(alerts.first), second = try XCTUnwrap(alerts.last)
        XCTAssertEqual(first.status, "resolved")
        let resolved = TimeInterval(try XCTUnwrap(first.resolvedAt)) - start.timeIntervalSince1970
        XCTAssertGreaterThan(resolved, 1800)
        XCTAssertLessThan(resolved, 2400)
        // The new outage counts from the last data before 40 min, not from minute 2.
        let secondStart = TimeInterval(try XCTUnwrap(second.startedAt)) - start.timeIntervalSince1970
        XCTAssertGreaterThan(secondStart, 1800)
        XCTAssertLessThanOrEqual(secondStart, 2400)
        XCTAssertNotEqual(second.status, "resolved")
        let status = await c.currentStatus()
        XCTAssertEqual(status.link.state, .probing)
        XCTAssertFalse(status.online)
    }

    /// A failed probe never hides data that arrives: once a data round succeeds the link is
    /// online and the offline condition is gone in the same step.
    func testDataRoundSuccessIsOnlineAtOnce() async throws {
        let (c, src, db, clock) = try makeSeeded()
        _ = await simulate(c, src, clock, seconds: 25 * 60, new: true) { t in
            src.lock.withLock { src.timeout = t >= 60 && t < 20 * 60 }
        }
        let status = await c.currentStatus()
        XCTAssertEqual(status.link.state, .online)
        XCTAssertTrue(status.online)
        XCTAssertEqual(status.live.consecutiveFailures, 0)
        XCTAssertTrue(try db.alerts(openOnly: true).filter { $0.code == "gateway.offline" }.isEmpty)
    }

    /// The offline alert keeps its 5 / 15 minute stages from the last contact.
    func testOfflineAlertTimingUnchangedByProbing() async throws {
        let (c, src, db, clock) = try makeSeeded()
        let start = clock.date
        _ = await simulate(c, src, clock, seconds: 4 * 60 + 50, new: true) { t in src.lock.withLock { src.timeout = t >= 60 } }
        XCTAssertTrue(try db.alerts(openOnly: true).isEmpty)
        _ = await simulate(c, src, clock, seconds: 90, new: true) { _ in } // ~5:30 since the last contact (t ≈ 50)
        var open = try db.alerts(openOnly: true)
        XCTAssertEqual(open.first?.status, "pending")
        clock.advance(0)
        for _ in 0..<20 { clock.advance(30); await c.evaluateAlerts(now: clock.date) }
        open = try db.alerts(openOnly: true)
        XCTAssertEqual(open.first?.level, "critical")
        XCTAssertEqual(open.first?.startedAt.map { $0 - Int64(start.timeIntervalSince1970) }.map { $0 < 60 }, true)
    }

    /// Retry while probing: one probe now, then nothing more for a minute.
    func testManualRetryWhileProbingIsRateLimited() async throws {
        let (c, src, _, clock) = try makeSeeded()
        await c.step(.live)
        src.lock.withLock { src.timeout = true }
        clock.advance(10); await c.step(.live)
        var status = await c.currentStatus()
        XCTAssertEqual(status.link.state, .probing)
        let next = try XCTUnwrap(status.link.nextAt)
        clock.advance(5)
        await c.manualPoll()
        status = await c.currentStatus()
        XCTAssertEqual(status.link.nextAt, Int64(clock.date.timeIntervalSince1970)) // due now
        await c.step(.live)
        XCTAssertEqual(src.lock.withLock { src.probes }, 1)
        clock.advance(20)
        await c.manualPoll()
        await c.step(.live)
        XCTAssertEqual(src.lock.withLock { src.probes }, 1) // not again within a minute
        status = await c.currentStatus()
        XCTAssertEqual(status.link.interval, 240) // backoff continued
        XCTAssertGreaterThan(try XCTUnwrap(status.link.nextAt), next)
        // Device / gateway loops send nothing while probing.
        let before = src.lock.withLock { src.requests }
        await c.step(.devices); await c.step(.gateway)
        XCTAssertEqual(src.lock.withLock { src.requests }, before)
    }
}
