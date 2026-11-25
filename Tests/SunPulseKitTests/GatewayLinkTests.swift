import XCTest
@testable import SunPulseKit

final class GatewayLinkTests: XCTestCase {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    func testBackoffSequenceAndCap() {
        XCTAssertEqual((0..<6).map { GatewayLink.interval(step: $0, cap: 180) }, [30, 60, 120, 180, 180, 180])
        XCTAssertEqual((0..<5).map { GatewayLink.interval(step: $0, cap: 300) }, [30, 60, 120, 240, 300])
        XCTAssertEqual((0..<3).map { GatewayLink.interval(step: $0, cap: 60) }, [30, 60, 60])
        XCTAssertEqual(GatewayLink.clampCap(10), 60)
        XCTAssertEqual(GatewayLink.clampCap(900), 300)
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
        XCTAssertEqual(l.nextAt, t0 + 50)
        XCTAssertEqual(l.since, t0 + 20)

        var t = GatewayLink()
        XCTAssertTrue(t.liveFailed(now: t0, timedOut: true, random: 0.5))
        XCTAssertEqual(t.state, .probing)
        XCTAssertTrue(t.unreachable)
    }

    func testProbingSchedulesOneProbeAtATime() {
        var l = GatewayLink()
        l.liveFailed(now: t0, timedOut: true, random: 0.5)
        XCTAssertEqual(l.due(now: t0 + 29), .none)
        XCTAssertEqual(l.due(now: t0 + 30), .probe)
        var now = t0 + 30
        var gaps: [TimeInterval] = []
        for _ in 0..<5 {
            l.probeResult(ok: false, now: now, random: 0.5)
            let next = l.nextAt!
            gaps.append(next.timeIntervalSince(now))
            now = next
        }
        XCTAssertEqual(gaps, [60, 120, 180, 180, 180])
        XCTAssertEqual(l.probes, 5)
    }

    func testRecoveryWaitsLogsInOnceThenTwoRounds() {
        var l = GatewayLink()
        l.liveFailed(now: t0, timedOut: true, random: 0.5)
        l.probeResult(ok: true, now: t0 + 30, random: 0.5)
        XCTAssertEqual(l.state, .recovering)
        XCTAssertFalse(l.unreachable)
        XCTAssertEqual(l.due(now: t0 + 89), .none)
        XCTAssertEqual(l.due(now: t0 + 90), .relogin)
        l.reloginResult(ok: true, now: t0 + 90, random: 0.5)
        XCTAssertEqual(l.due(now: t0 + 90), .round)
        XCTAssertFalse(l.roundResult(ok: true, now: t0 + 91, random: 0.5))
        XCTAssertEqual(l.nextAt, t0 + 121)
        XCTAssertEqual(l.due(now: t0 + 121), .round)
        XCTAssertTrue(l.roundResult(ok: true, now: t0 + 121, random: 0.5))
        XCTAssertEqual(l.state, .online)
        XCTAssertNil(l.nextAt)
        XCTAssertNil(l.since)
        // A later outage starts over at 30 s.
        l.liveFailed(now: t0 + 500, timedOut: true, random: 0.5)
        XCTAssertEqual(l.interval, 30)
    }

    func testFailedRecoveryFallsBackToSixtySeconds() {
        for failAt in ["relogin", "round1", "round2"] {
            var l = GatewayLink()
            l.liveFailed(now: t0, timedOut: true, random: 0.5)
            l.probeResult(ok: true, now: t0 + 30, random: 0.5)
            let now = t0 + 90
            l.reloginResult(ok: failAt != "relogin", now: now, random: 0.5)
            if failAt != "relogin" { l.roundResult(ok: failAt != "round1", now: now, random: 0.5) }
            if failAt == "round2" { l.roundResult(ok: false, now: now + 30, random: 0.5) }
            XCTAssertEqual(l.state, .probing, failAt)
            XCTAssertEqual(l.interval, 60, failAt)
            let base = failAt == "round2" ? now + 30 : now
            XCTAssertEqual(l.nextAt, base + 60, failAt)
            // and keeps backing off from there
            l.probeResult(ok: false, now: base + 60, random: 0.5)
            XCTAssertEqual(l.interval, 120, failAt)
        }
    }

    func testManualRetryOncePerMinuteKeepsBackoff() {
        var l = GatewayLink()
        l.liveFailed(now: t0, timedOut: true, random: 0.5)
        l.probeResult(ok: false, now: t0 + 30, random: 0.5)
        l.probeResult(ok: false, now: t0 + 90, random: 0.5) // interval 120, next at +210
        XCTAssertTrue(l.manualRetry(now: t0 + 100))
        XCTAssertEqual(l.due(now: t0 + 100), .probe)
        XCTAssertFalse(l.manualRetry(now: t0 + 140)) // within a minute
        l.probeResult(ok: false, now: t0 + 100, random: 0.5)
        XCTAssertEqual(l.interval, 180) // the backoff continued, not reset to 30
        XCTAssertFalse(l.manualRetry(now: t0 + 150))
        XCTAssertEqual(l.due(now: t0 + 150), .none)
        XCTAssertTrue(l.manualRetry(now: t0 + 161))
        // Online and recovering: nothing to schedule here.
        var online = GatewayLink()
        XCTAssertFalse(online.manualRetry(now: t0))
    }
}
