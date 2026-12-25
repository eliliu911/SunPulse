import XCTest
@testable import SunPulseKit
import SunPulseStore
@testable import SunPulseDaemon
import SunPulseClient

/// One alert rule that fails must not silence the others (0.11.35).
final class AlertFaultTests: XCTestCase {
    let serials = (1...6).map { "E0000000000000\($0)" }

    func make() throws -> (Collector, FakeSource, SunPulseDatabase, TestClock) {
        let (c, src, db, clock) = try CollectorTests().make()
        src.lock.withLock { src.pvKW = 3.0; for sn in serials { src.panels[sn] = 0.25 } }
        return (c, src, db, clock)
    }
    func run(_ c: Collector, _ src: FakeSource, _ clock: TestClock, minutes: Int) async {
        for _ in 0..<(minutes / 5) {
            clock.advance(300)
            src.lock.withLock { src.now = clock.date; src.imported += 0.1; src.pvLifetime += 0.1 }
            await c.tick(.live); await c.tick(.devices)
        }
    }
    /// A roof layout that cannot be read: the panels' facings are unknown.
    func breakLayout(_ db: SunPulseDatabase) throws {
        try db.writer.write { try $0.execute(sql: "INSERT OR REPLACE INTO roof_layout (id, json, updated) VALUES (1, '{', 0)") }
    }
    /// Without `meter.stale`: the fake gateway's production meter never changes.
    func alerts(_ db: SunPulseDatabase) throws -> [AlertRow] { try db.alerts().filter { $0.code != "meter.stale" } }
    func open(_ db: SunPulseDatabase) throws -> [AlertRow] { try alerts(db).filter { $0.resolvedAt == nil } }

    func testUnreadableRoofLayoutDoesNotStopTheOtherRules() async throws {
        let (c, src, db, clock) = try make()
        await run(c, src, clock, minutes: 40)
        try breakLayout(db)
        src.lock.withLock { src.frozen = [serials[1]] }
        await run(c, src, clock, minutes: 40)
        // Whether a panel reports has nothing to do with where it is on the roof.
        XCTAssertEqual(try open(db).filter { $0.code == "panel.silent" }.map(\.deviceSerial), [serials[1]])
        src.lock.withLock { src.fail = true }
        await run(c, src, clock, minutes: 20)
        XCTAssertEqual(try open(db).first { $0.code == "gateway.offline" }?.level, "critical")
    }

    func testUnreadableGatewaySamplesDoNotStopTheOtherRules() async throws {
        let (c, src, db, clock) = try make()
        await run(c, src, clock, minutes: 40)
        try await db.writer.write { try $0.execute(sql: "ALTER TABLE gateway_sample RENAME TO gateway_sample_x") }
        src.lock.withLock { src.frozen = [serials[1]] }
        await run(c, src, clock, minutes: 40)
        XCTAssertEqual(try open(db).filter { $0.code == "panel.silent" }.map(\.deviceSerial), [serials[1]])
        src.lock.withLock { src.fail = true }
        await run(c, src, clock, minutes: 20)
        XCTAssertEqual(try open(db).first { $0.code == "gateway.offline" }?.level, "critical")
    }

    /// A failing rule becomes one alert after 10 minutes, stays one through the night and ends when the
    /// rule works again. The device poll itself did not fail.
    func testFailingRulesAreReportedOnce() async throws {
        let (c, src, db, clock) = try make()
        func failed() throws -> [AlertRow] { try db.alerts().filter { $0.code == "service.rule_failed" } }
        await run(c, src, clock, minutes: 40)
        XCTAssertEqual(try alerts(db).map(\.code), [])
        try breakLayout(db)
        await run(c, src, clock, minutes: 10)
        XCTAssertEqual(try failed().count, 0) // first seen 5 minutes ago
        await run(c, src, clock, minutes: 5)
        let a = try XCTUnwrap(failed().first)
        XCTAssertEqual(a.level, "warning")
        XCTAssertEqual(a.params["rules"], "panel.low_output,panel.hotspot")
        XCTAssertEqual(a.params["count"], "2")
        XCTAssertFalse(a.params["error"]?.isEmpty ?? true)
        let devices = await c.currentStatus().devices
        XCTAssertEqual(devices.consecutiveFailures, 0)
        await run(c, src, clock, minutes: 24 * 60)
        XCTAssertEqual(try failed().map(\.id), [a.id])
        XCTAssertNil(try failed()[0].resolvedAt)
        try await db.writer.write { try $0.execute(sql: "DELETE FROM roof_layout") }
        await run(c, src, clock, minutes: 5)
        XCTAssertNotNil(try failed()[0].resolvedAt)
        XCTAssertEqual(try failed().count, 1)
    }

    /// Failing is not recovery, and what was not seen does not count as waiting time.
    func testFailingRuleKeepsItsAlertsAndForgetsWaitingTimes() async throws {
        let (c, src, db, clock) = try make()
        let g = try db.addPanelGroup(name: "AR-01", azimuth: 180, expectedCount: 6)
        await run(c, src, clock, minutes: 5)
        try db.assignPanels(serials, to: g.id)
        func low() throws -> [AlertRow] { try db.alerts().filter { $0.code == "panel.low_output" } }
        func repair() async throws { try await db.writer.write { try $0.execute(sql: "DELETE FROM roof_layout") } }
        src.lock.withLock { src.panels[serials[0]] = 0.1 }
        await run(c, src, clock, minutes: 40)
        XCTAssertEqual(try low().map(\.deviceSerial), [serials[0]])
        // A second panel is low for 10 minutes, then the rule fails for 40.
        src.lock.withLock { src.panels[serials[1]] = 0.1 }
        await run(c, src, clock, minutes: 10)
        try breakLayout(db)
        await run(c, src, clock, minutes: 40)
        XCTAssertNil(try low()[0].resolvedAt); XCTAssertNil(try low()[0].clearingSince)
        try await repair()
        await run(c, src, clock, minutes: 10)
        XCTAssertEqual(try low().map(\.deviceSerial), [serials[0]], "not known to have been low meanwhile")
        // A failure of one round does not start the waiting over.
        try breakLayout(db); await run(c, src, clock, minutes: 5); try await repair()
        await run(c, src, clock, minutes: 20)
        XCTAssertEqual(Set(try low().map(\.deviceSerial)), [serials[0], serials[1]])
        XCTAssertFalse(try db.alerts().contains { $0.code == "service.rule_failed" && $0.resolvedAt == nil })
    }

    /// Switching a failing rule off ends the report.
    func testSwitchedOffRuleCannotFail() async throws {
        let (c, src, db, clock) = try make()
        try breakLayout(db)
        await run(c, src, clock, minutes: 20)
        XCTAssertEqual(try open(db).map(\.code), ["service.rule_failed"])
        var config = c.config
        for id in [AlertRule.ID.panelLow, .panelHotspot] { config.alertRules[id] = AlertRuleConfig(on: false) }
        await c.update(config: config)
        await run(c, src, clock, minutes: 5)
        XCTAssertEqual(try open(db).map(\.code), [])
    }

    /// Alerts that cannot be read or written at all: only the status can say so.
    func testUnreadableAlertsShowInTheStatus() async throws {
        let (c, src, db, clock) = try make()
        await run(c, src, clock, minutes: 5)
        var status = await c.currentStatus()
        XCTAssertNil(status.alertError)
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(status), as: UTF8.self).contains("alertError"))
        try await db.writer.write { try $0.execute(sql: "ALTER TABLE alert RENAME TO alert_x") }
        await run(c, src, clock, minutes: 5)
        status = await c.currentStatus()
        let seen = try JSONDecoder().decode(APIStatus.self, from: JSONEncoder().encode(status))
        XCTAssertTrue(seen.alertError?.contains("no such table: alert") ?? false, seen.alertError ?? "nil")
        try await db.writer.write { try $0.execute(sql: "ALTER TABLE alert_x RENAME TO alert") }
        await run(c, src, clock, minutes: 5)
        status = await c.currentStatus()
        XCTAssertNil(status.alertError)
    }
}
