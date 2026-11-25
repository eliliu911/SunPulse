import XCTest
@testable import SunPulseKit

final class GatewayLinkTests: XCTestCase {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    /// 0.11.4: probes start at 2 minutes and grow to the cap (default 5 minutes, settable 2–5).
    func testBackoffSequenceAndCap() {
        XCTAssertEqual(GatewayLink.firstProbe, 120)
        XCTAssertEqual(GatewayLink.defaultCap, 300)
        XCTAssertEqual((0..<5).map { GatewayLink.interval(step: $0, cap: GatewayLink.defaultCap) }, [120, 240, 300, 300, 300])
        XCTAssertEqual((0..<4).map { GatewayLink.interval(step: $0, cap: 180) }, [120, 180, 180, 180])
        XCTAssertEqual((0..<3).map { GatewayLink.interval(step: $0, cap: 120) }, [120, 120, 120])
        XCTAssertEqual(GatewayLink.clampCap(60), 120) // below 2 minutes is not allowed any more
        XCTAssertEqual(GatewayLink.clampCap(900), 300)
        XCTAssertEqual(GatewayLink().cap, 300)
    }

    func testJitterStaysWithinTenPercent() {
        XCTAssertEqual(GatewayLink.jittered(100, random: 0), 90, accuracy: 1e-9)
        XCTAssertEqual(GatewayLink.jittered(100, random: 1), 110, accuracy: 1e-9)
        XCTAssertEqual(GatewayLink.jittered(100, random: 0.5), 100, accuracy: 1e-9)
        for _ in 0..<1000 {
            let j = GatewayLink.jittered(180, random: Double.random(in: 0...1))
            XCTAssert((162...198).contains(j))
        }
        XCTAssertEqual(GatewayLink.jittered(100, random: 7), 110, accuracy: 1e-9) // clamped
    }

    func testTwoFailuresOrOneTimeoutStartProbing() {
        var l = GatewayLink()
        XCTAssertFalse(l.liveFailed(now: t0, timedOut: false, random: 0.5))
        XCTAssertEqual(l.state, .online)
        l.liveSucceeded()
        XCTAssertFalse(l.liveFailed(now: t0, timedOut: false, random: 0.5)) // the count restarted
        XCTAssertTrue(l.liveFailed(now: t0 + 20, timedOut: false, random: 0.5))
        XCTAssertEqual(l.state, .probing)
        XCTAssertEqual(l.nextAt, t0 + 140)
        XCTAssertEqual(l.since, t0 + 20)

        var t = GatewayLink()
        XCTAssertTrue(t.liveFailed(now: t0, timedOut: true, random: 0.5))
        XCTAssertEqual(t.state, .probing)
        XCTAssertTrue(t.unreachable)
    }

    func testProbingSchedulesOneProbeAtATime() {
        var l = GatewayLink()
        l.liveFailed(now: t0, timedOut: true, random: 0.5)
        XCTAssertEqual(l.due(now: t0 + 119), .none)
        XCTAssertEqual(l.due(now: t0 + 120), .probe)
        var now = t0 + 120
        var gaps: [TimeInterval] = []
        for _ in 0..<5 {
            l.probeResult(ok: false, now: now, random: 0.5)
            let next = l.nextAt!
            gaps.append(next.timeIntervalSince(now))
            now = next
        }
        XCTAssertEqual(gaps, [240, 300, 300, 300, 300])
        // With jitter every gap stays within ±10 % of its interval.
        var j = GatewayLink()
        j.liveFailed(now: t0, timedOut: true, random: 0)
        XCTAssertEqual(j.nextAt!.timeIntervalSince(t0), 108, accuracy: 1e-9)
        j.probeResult(ok: false, now: t0, random: 1)
        XCTAssertEqual(j.nextAt!.timeIntervalSince(t0), 264, accuracy: 1e-9)
        XCTAssertEqual(l.probes, 5)
    }

    /// The first real data after the login ends the outage (0.11.1: one round, not two).
    func testRecoveryWaitsLogsInOnceThenFirstDataIsOnline() {
        var l = GatewayLink()
        l.liveFailed(now: t0, timedOut: true, random: 0.5)
        l.probeResult(ok: true, now: t0 + 120, random: 0.5)
        XCTAssertEqual(l.state, .recovering)
        XCTAssertFalse(l.unreachable)
        XCTAssertEqual(l.due(now: t0 + 179), .none)
        XCTAssertEqual(l.due(now: t0 + 180), .relogin)
        l.reloginResult(ok: true, now: t0 + 180, random: 0.5)
        XCTAssertEqual(l.due(now: t0 + 180), .round)
        XCTAssertTrue(l.roundResult(ok: true, now: t0 + 181, random: 0.5))
        XCTAssertEqual(l.state, .online)
        XCTAssertNil(l.nextAt)
        XCTAssertNil(l.since)
        // A later outage starts over at 2 minutes.
        l.liveFailed(now: t0 + 500, timedOut: true, random: 0.5)
        XCTAssertEqual(l.interval, 120)
    }

    func testFailedRecoveryFallsBackToFourMinutes() {
        for failAt in ["relogin", "round1"] {
            var l = GatewayLink()
            l.liveFailed(now: t0, timedOut: true, random: 0.5)
            l.probeResult(ok: true, now: t0 + 120, random: 0.5)
            let now = t0 + 180
            l.reloginResult(ok: failAt != "relogin", now: now, random: 0.5)
            if failAt != "relogin" { l.roundResult(ok: failAt != "round1", now: now, random: 0.5) }
            XCTAssertEqual(l.state, .probing, failAt)
            XCTAssertEqual(l.interval, 240, failAt)
            let base = now
            XCTAssertEqual(l.nextAt, base + 240, failAt)
            // and keeps backing off from there, up to the cap
            l.probeResult(ok: false, now: base + 240, random: 0.5)
            XCTAssertEqual(l.interval, 300, failAt)
        }
    }

    func testManualRetryOncePerMinuteKeepsBackoff() {
        var l = GatewayLink()
        l.liveFailed(now: t0, timedOut: true, random: 0.5)
        l.probeResult(ok: false, now: t0 + 120, random: 0.5) // interval 240, next at +360
        XCTAssertTrue(l.manualRetry(now: t0 + 130))
        XCTAssertEqual(l.due(now: t0 + 130), .probe)
        XCTAssertFalse(l.manualRetry(now: t0 + 140)) // within a minute
        l.probeResult(ok: false, now: t0 + 130, random: 0.5)
        XCTAssertEqual(l.interval, 300) // the backoff continued, not reset to 2 minutes
        XCTAssertFalse(l.manualRetry(now: t0 + 150))
        XCTAssertEqual(l.due(now: t0 + 150), .none)
        XCTAssertTrue(l.manualRetry(now: t0 + 191))
        // Online and recovering: nothing to schedule here.
        var online = GatewayLink()
        XCTAssertFalse(online.manualRetry(now: t0))
    }
}
