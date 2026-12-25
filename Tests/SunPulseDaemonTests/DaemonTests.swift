import XCTest
import Hummingbird
import HummingbirdTesting
@testable import SunPulseKit
import SunPulseStore
@testable import SunPulseDaemon
import SunPulseClient

/// Fake gateway shaped like the real PV-only PVS6: livedata net/load "nan", per-field meters,
/// no inverters at night, device clock ~4 h behind.
final class InverterQuietPeriodTests: XCTestCase {
    /// By day 15 minutes; at night an hour, shortened so it never runs past sunrise (min 15 min).
    func testQuietPeriodByDayNightAndNearSunrise() throws {
        var c = DaemonConfig(host: "https://pvs.test")
        c.latitude = 37.77; c.longitude = -122.42; c.timeZone = "America/Los_Angeles"
        let tz = TimeZone(identifier: "America/Los_Angeles")!
        var cal = Calendar(identifier: .gregorian); cal.timeZone = tz
        func at(_ h: Int, _ m: Int = 0) -> Date { cal.date(from: DateComponents(year: 2026, month: 11, day: 27, hour: h, minute: m))! }
        XCTAssertEqual(Collector.inverterQuietPeriod(now: at(12), config: c), PVSClient.quietPeriod)
        XCTAssertEqual(Collector.inverterQuietPeriod(now: at(23), config: c), PVSClient.nightQuietPeriod)
        XCTAssertEqual(Collector.inverterQuietPeriod(now: at(2), config: c), PVSClient.nightQuietPeriod)
        let rise = try XCTUnwrap(SolarClock.day(for: at(12), latitude: 37.77, longitude: -122.42, timeZone: tz).sunrise)
        let p = Collector.inverterQuietPeriod(now: rise.addingTimeInterval(-30 * 60), config: c)
        XCTAssertEqual(p, 30 * 60, accuracy: 1, "30 minutes before sunrise: quiet only until sunrise")
        XCTAssertEqual(Collector.inverterQuietPeriod(now: rise.addingTimeInterval(-5 * 60), config: c), PVSClient.quietPeriod)
    }
}

final class BundleBuildTests: XCTestCase {
    /// sunpulsed reads the build of the app bundle it runs from (Contents/Helpers/sunpulsed).
    func testBundleBuildFromHelpersPath() throws {
        let app = FileManager.default.temporaryDirectory.appendingPathComponent("bb-\(UUID().uuidString)/SunPulse.app")
        let helpers = app.appendingPathComponent("Contents/Helpers")
        try FileManager.default.createDirectory(at: helpers, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: app.deletingLastPathComponent()) }
        try (["CFBundleVersion": "202611272100"] as NSDictionary).write(to: app.appendingPathComponent("Contents/Info.plist"))
        let exe = helpers.appendingPathComponent("sunpulsed")
        FileManager.default.createFile(atPath: exe.path, contents: Data())
        XCTAssertEqual(CollectorStatus.bundleBuild(executable: exe), "202611272100")
        XCTAssertNil(CollectorStatus.bundleBuild(executable: URL(fileURLWithPath: "/usr/local/bin/sunpulsed")))
    }
}

final class FakeSource: PVSSource, @unchecked Sendable {
    let lock = NSLock()
    var pvLifetime = 12345.67
    var imported = 10000.0
    var exported = 11000.0
    var fail = false
    /// Fail like an unreachable host: every request times out.
    var timeout = false
    /// Requests that reached the "gateway" (each method = one request here).
    var requests = 0
    var probes = 0
    var logins = 0
    var certMismatch = false
    var flashWear: Double? = 30
    /// Site PV (livedata pv_p), kW.
    var pvKW = 0.0
    var panelLifetime = 100.0
    /// Panel outputs (kW) keyed by serial; `frozen` panels keep their old report time.
    var panels: [String: Double] = [:]
    var frozen: Set<String> = []
    var reportTime: [String: Date] = [:]
    /// Heat-sink temperature per serial (default 30 °C).
    var heat: [String: Double] = [:]
    /// The gateway answers the meter query with nothing.
    var noMeters = false
    var now = Date()

    func vars() -> ([String: Any], [String: Any]) {
        lock.withLock {
            let live: [String: Any] = ["/sys/livedata/pv_p": "\(pvKW)", "/sys/livedata/pv_en": "\(pvLifetime)",
                                       "/sys/livedata/net_p": "nan", "/sys/livedata/site_load_p": "nan",
                                       "/sys/livedata/soc": "nan", "/sys/livedata/time": "1795390157"]
            let meters: [String: Any] = [
                "/sys/devices/meter/0/sn": "PVS6M00000001c", "/sys/devices/meter/0/prodMdlNm": "PVS6M0400c",
                "/sys/devices/meter/0/p3phsumKw": "1.362024",
                "/sys/devices/meter/0/posLtea3phsumKwh": "\(imported)",
                "/sys/devices/meter/0/negLtea3phsumKwh": "\(exported)",
                "/sys/devices/meter/0/msmtEps": "2026-11-22T23:20:00Z",
                "/sys/devices/meter/1/sn": "PVS6M00000001p", "/sys/devices/meter/1/prodMdlNm": "PVS6M0400p",
                "/sys/devices/meter/1/p3phsumKw": "0.002413", "/sys/devices/meter/1/netLtea3phsumKwh": "\(pvLifetime)",
            ]
            return (live, meters)
        }
    }

    func check() throws {
        lock.withLock { requests += 1 }
        if lock.withLock({ timeout }) { throw URLError(.timedOut) }
        if lock.withLock({ certMismatch }) { throw PVSError.certificateMismatch(expected: String(repeating: "a", count: 64), actual: String(repeating: "b", count: 64)) }
        if lock.withLock({ fail }) { throw PVSError.http(status: 503, body: "") }
    }
    func liveData() async throws -> LiveData? { try check(); return VarserverParser.liveData(from: vars().0) }
    func meters() async throws -> [MeterReading] {
        try check()
        return lock.withLock { noMeters } ? [] : VarserverParser.meters(from: vars().1)
    }
    func inverters() async throws -> [InverterReading] {
        try check()
        return lock.withLock {
            panels.keys.sorted().map { sn in
                if !frozen.contains(sn) || reportTime[sn] == nil { reportTime[sn] = now }
                return InverterReading(serial: sn, model: "AC_Module_Type_H", measuredAt: reportTime[sn], acKW: panels[sn]!,
                                       acVolts: 240, acAmps: nil, frequencyHz: 60, heatsinkC: heat[sn] ?? 30, lifetimeKWh: panelLifetime,
                                       dcVolts: 40, dcAmps: 6, dcKW: nil)
            }
        }
    }
    func probe() async throws { lock.withLock { probes += 1 }; try check() }
    func relogin() async throws { lock.withLock { logins += 1 }; try check() }
    func requestCount() async -> Int { lock.withLock { requests } }
    func gateway() async throws -> GatewayInfo {
        try check()
        return GatewayInfo(serial: "ZT00000000000TEST", model: "PVS6", softwareVersion: "2025.10.20.61846",
                           hardwareVersion: "6.02", uptimeSeconds: 3244.73, cpuPercent: 66, ramPercent: 6,
                           flashPercent: 73, flashWearPercent: lock.withLock { flashWear })
    }
}

final class TestClock: @unchecked Sendable {
    let lock = NSLock()
    /// 2026-11-22 12:00 PST — midday, so the sun is high at the test location.
    var now = Date(timeIntervalSince1970: 1_795_377_600)
    func advance(_ s: TimeInterval) { lock.withLock { now += s } }
    var date: Date { lock.withLock { now } }
}

final class CollectorTests: XCTestCase {
    func make() throws -> (Collector, FakeSource, SunPulseDatabase, TestClock) {
        let src = FakeSource(), clock = TestClock()
        let db = try SunPulseDatabase.inMemory(timeZone: TimeZone(identifier: "America/Los_Angeles")!)
        var config = DaemonConfig(host: "https://pvs.test")
        config.latitude = 34.05; config.longitude = -118.24; config.timeZone = "America/Los_Angeles"
        let c = Collector(source: src, db: db, config: config, clock: { clock.date })
        return (c, src, db, clock)
    }

    func testLivePollUsesReceiveTimeAndMeterGrid() async throws {
        let (c, _, db, clock) = try make()
        let wait = await c.tick(.live)
        XCTAssertEqual(wait, 20)
        let live = try XCTUnwrap(db.latestLive())
        XCTAssertEqual(live.ts, Int64(clock.date.timeIntervalSince1970)) // not the device's 1795390157
        XCTAssertEqual(live.pvKW, 0)
        XCTAssertEqual(try XCTUnwrap(live.gridKW), 1.362024, accuracy: 1e-9)
        XCTAssertEqual(live.gridSource, "meter")
        let status = await c.currentStatus()
        XCTAssertTrue(status.online)
    }

    /// 0.11.4: a live poll is one request (livedata); meters come from the 5-minute device poll and
    /// are only fetched by the live poll until that has run.
    func testLivePollReadsMetersOnlyUntilDevicePollHasThem() async throws {
        let (c, src, db, clock) = try make()
        await c.tick(.live)
        XCTAssertEqual(src.lock.withLock { src.requests }, 2) // livedata + meters (none cached yet)
        for _ in 0..<5 { clock.advance(20); await c.tick(.live) }
        XCTAssertEqual(src.lock.withLock { src.requests }, 7) // one request per live poll
        XCTAssertEqual(try XCTUnwrap(db.latestLive()?.gridKW), 1.362024, accuracy: 1e-9) // grid from the cached meter
        await c.tick(.devices)
        XCTAssertEqual(src.lock.withLock { src.requests }, 9) // meters + inverters
        let meters = await c.latestMeters
        XCTAssertEqual(meters?.count, 2)
    }

    /// The first gateway read logs which health fields the firmware has (no values, nothing secret).
    func testHealthFieldsSummary() {
        let g = GatewayInfo(serial: nil, model: nil, softwareVersion: nil, hardwareVersion: nil, uptimeSeconds: 1,
                            cpuPercent: 2, ramPercent: nil, flashPercent: 4, flashWearPercent: nil)
        XCTAssertEqual(Collector.healthFields(g), "uptime yes, cpu yes, ram no, flash yes, flash wear no")
    }

    /// Requests per minute with the default intervals, online: live 3/min, devices 0.4/min,
    /// gateway info 2 per hour — about 3.4/min (0.11.3: ~14/min).
    func testDefaultRequestRate() {
        let c = DaemonConfig(host: "https://pvs.test")
        let perMinute = 60 / c.liveInterval * 1 + 60 / c.deviceInterval * 2 + 60 / c.gatewayInterval * 2
        XCTAssertEqual(perMinute, 3.433, accuracy: 0.01)
    }

    func testMaintenanceAppliesRetentionHourly() async throws {
        let (c, _, db, clock) = try make()
        let t0 = clock.date
        await c.tick(.live)
        await c.maintain()
        XCTAssertFalse(try db.powerHistory(from: t0.addingTimeInterval(-60), to: t0.addingTimeInterval(60), step: 60).isEmpty)
        clock.advance(31 * 86_400) // past the 30-day live retention
        await c.maintain()
        XCTAssertTrue(try db.powerHistory(from: t0.addingTimeInterval(-60), to: t0.addingTimeInterval(60), step: 60).isEmpty)
    }

    func testEnergyFromCounterDifferences() async throws {
        let (c, src, db, clock) = try make()
        await c.tick(.live)
        src.lock.withLock { src.imported += 0.5; src.exported += 0.1; src.pvLifetime += 0.2 }
        clock.advance(10)
        await c.tick(.devices) // new meter readings arrive with the device poll
        await c.tick(.live)
        let day = try XCTUnwrap(db.energy(.day).first)
        XCTAssertEqual(day.importedKWh, 0.5, accuracy: 1e-6)
        XCTAssertEqual(day.exportedKWh, 0.1, accuracy: 1e-6)
        XCTAssertEqual(day.pvKWh, 0.2, accuracy: 1e-6)
    }

    /// 0.11.26: an empty meter answer is no reading. Grid power stays known, and the energy of those
    /// minutes is booked once the meters answer again (it used to be lost).
    func testEmptyMeterAnswerLosesNothing() async throws {
        let (c, src, db, clock) = try make()
        await c.tick(.devices); await c.tick(.live)
        src.lock.withLock { src.noMeters = true; src.imported += 0.3; src.exported += 0.1 }
        clock.advance(300); await c.tick(.devices); await c.tick(.live)
        XCTAssertEqual(try XCTUnwrap(db.latestLive()?.gridKW), 1.362024, accuracy: 1e-9)
        XCTAssertEqual(try db.latestLive()?.importedLifetimeKWh, 10000)
        src.lock.withLock { src.noMeters = false; src.imported += 0.2 }
        clock.advance(300); await c.tick(.devices); await c.tick(.live)
        let day = try XCTUnwrap(db.energy(.day).first)
        XCTAssertEqual(day.importedKWh, 0.5, accuracy: 1e-6)
        XCTAssertEqual(day.exportedKWh, 0.1, accuracy: 1e-6)
    }

    /// Meters that stay away are not papered over: after three empty answers grid power is unknown,
    /// but the counters are still remembered.
    func testMetersMissingForLongLeaveGridUnknown() async throws {
        let (c, src, db, clock) = try make()
        await c.tick(.devices); await c.tick(.live)
        src.lock.withLock { src.noMeters = true }
        for i in 1...4 {
            clock.advance(300); await c.tick(.devices); await c.tick(.live)
            XCTAssertEqual(try db.latestLive()?.gridKW == nil, i == 4, "after \(i) empty answers")
        }
        src.lock.withLock { src.noMeters = false; src.imported += 1 }
        clock.advance(300); await c.tick(.devices); await c.tick(.live)
        XCTAssertEqual(try XCTUnwrap(db.energy(.day).first).importedKWh, 1, accuracy: 1e-6)
        XCTAssertNotNil(try db.latestLive()?.gridKW)
    }

    /// After an outage the first live poll still has the meters from before it. Their energy belongs
    /// to the outage, not to the quarter hour in which they answer again.
    func testOutageGridEnergyGoesToTheGap() async throws {
        let (c, src, db, clock) = try make()
        await c.tick(.devices); await c.tick(.live)
        src.lock.withLock { src.imported += 4; src.pvLifetime += 2 }
        clock.advance(3 * 3600)
        await c.tick(.live)
        clock.advance(20)
        await c.tick(.devices); await c.tick(.live)
        let from = clock.date.addingTimeInterval(-86_400), to = clock.date.addingTimeInterval(3600)
        let gaps = try db.energyGaps(from: from, to: to)
        XCTAssertEqual(gaps.count, 1)
        XCTAssertEqual(gaps[0].importedKWh, 4, accuracy: 1e-6)
        XCTAssertEqual(gaps[0].pvKWh, 2, accuracy: 1e-6)
        XCTAssertEqual(try db.energySlots(from: from, to: to).reduce(0) { $0 + $1.totals.importedKWh }, 0, accuracy: 1e-6)
        XCTAssertEqual(try XCTUnwrap(db.energy(.day).first).importedKWh, 4, accuracy: 1e-6) // same day: in its total
    }

    func testEnergyContinuesAcrossRestart() async throws {
        let (c, src, db, clock) = try make()
        await c.tick(.live)
        src.lock.withLock { src.imported += 1 }
        clock.advance(60)
        let restarted = Collector(source: src, db: db, config: DaemonConfig(host: "https://pvs.test"),
                                  clock: { clock.date })
        _ = c
        await restarted.tick(.live)
        XCTAssertEqual(try XCTUnwrap(db.energy(.day).first).importedKWh, 1, accuracy: 1e-6)
    }

    func testBackoffOfflineAlertAndRecovery() async throws {
        let (c, src, db, clock) = try make()
        await c.tick(.live)
        let lastContact = clock.date
        src.lock.withLock { src.fail = true }
        var waits: [TimeInterval] = []
        for _ in 0..<6 { clock.advance(60); waits.append(await c.tick(.live)) }
        XCTAssertEqual(waits, [40, 80, 160, 300, 300, 300])
        let status = await c.currentStatus()
        XCTAssertFalse(status.online)
        XCTAssertEqual(status.live.consecutiveFailures, 6)
        // 5 minutes down: yellow (pending warning), dated from the last contact.
        var open = try db.alerts(openOnly: true)
        XCTAssertEqual(open.map(\.code), ["gateway.offline"])
        XCTAssertEqual(open.first?.status, "pending")
        XCTAssertEqual(open.first?.level, "warning")
        XCTAssertEqual(open.first?.startedAt, Int64(lastContact.timeIntervalSince1970))
        XCTAssertEqual(open.first?.params["minutes"], "6")

        // 16 minutes down (the evaluation loop runs between the backed-off polls): critical.
        for _ in 0..<10 { clock.advance(60); await c.evaluateAlerts(now: clock.date) }
        open = try db.alerts(openOnly: true)
        XCTAssertEqual(open.first?.status, "active")
        XCTAssertEqual(open.first?.level, "critical")
        XCTAssertEqual(open.first?.params["minutes"], "16")

        // Real data back: the alert resolves at once, dated at that poll (0.11.1: no debounce —
        // data from the gateway is proof it is reachable).
        src.lock.withLock { src.fail = false }
        clock.advance(60)
        let recoveredAt = Int64(clock.date.timeIntervalSince1970)
        let recovered = await c.tick(.live)
        XCTAssertEqual(recovered, 20)
        XCTAssertTrue(try db.alerts(openOnly: true).isEmpty)
        let done = try XCTUnwrap(db.alerts().first)
        XCTAssertEqual(done.resolvedAt, recoveredAt)
        XCTAssertEqual(done.status, "resolved")
        XCTAssertEqual((done.resolvedAt! - done.startedAt!) / 60, 17)
    }

    /// A short blip (< 5 min) never shows; a flap during the recovery debounce keeps the same alert.
    func testOfflineFlapKeepsOneAlert() async throws {
        let (c, src, db, clock) = try make()
        await c.tick(.live)
        src.lock.withLock { src.fail = true }
        for _ in 0..<3 { clock.advance(60); await c.tick(.live) }
        XCTAssertTrue(try db.alerts().isEmpty)
        src.lock.withLock { src.fail = false }
        clock.advance(60); await c.tick(.live)
        XCTAssertTrue(try db.alerts().isEmpty)
        src.lock.withLock { src.fail = true }
        for _ in 0..<16 { clock.advance(60); await c.evaluateAlerts(now: clock.date); await c.tick(.live) }
        src.lock.withLock { src.fail = false }
        clock.advance(60); await c.tick(.live)                    // recovered …
        src.lock.withLock { src.fail = true }
        clock.advance(60); await c.tick(.live)                    // … down again within the debounce
        src.lock.withLock { src.fail = false }
        for _ in 0..<6 { clock.advance(60); await c.tick(.live) }
        XCTAssertEqual(try db.alerts().filter { $0.code == "gateway.offline" }.count, 1)
        XCTAssertTrue(try db.alerts(openOnly: true).isEmpty)
    }

    func testCertificateMismatchAlertRaisedAndCleared() async throws {
        let (c, src, db, clock) = try make()
        src.lock.withLock { src.certMismatch = true }
        await c.tick(.live)
        let open = try db.alerts(openOnly: true)
        XCTAssertEqual(open.map(\.code), ["gateway.certificate_mismatch"]) // at once, not after 5 minutes
        XCTAssertEqual(open.first?.params, ["expected": "aaaaaaaaaaaaaaaa", "actual": "bbbbbbbbbbbbbbbb"])
        src.lock.withLock { src.certMismatch = false }
        clock.advance(60)
        await c.tick(.live)
        XCTAssertTrue(try db.alerts(openOnly: true).isEmpty)
    }

    func testDevicesAndGateway() async throws {
        let (c, src, db, _) = try make()
        await c.tick(.devices)
        await c.tick(.gateway)
        XCTAssertEqual(try db.latestMeters().map(\.kind), ["consumption", "production"])
        XCTAssertTrue(try db.latestInverters().isEmpty)
        XCTAssertEqual(try db.latestGateway()?.softwareVersion, "2025.10.20.61846")
        XCTAssertTrue(try db.alerts().isEmpty)
        src.lock.withLock { src.flashWear = 90 }
        await c.tick(.gateway)
        XCTAssertEqual(try db.alerts(openOnly: true).first?.code, "gateway.flash_wear")
        XCTAssertEqual(try db.alerts(openOnly: true).first?.params, ["percent": "90"])
    }

    /// One collector cycle at the test clock: live (site PV) then devices.
    func cycle(_ c: Collector, _ src: FakeSource, _ clock: TestClock) async {
        src.lock.withLock { src.now = clock.date }
        await c.tick(.live)
        await c.tick(.devices)
    }

    /// 0.11.21: a heat tail after a brief output dip (hot for ~20 minutes) raises no alert; a heat
    /// sink that stays above the threshold for the rule's 30 minutes does.
    func testHotspotNeedsThirtyMinutes() async throws {
        let (c, src, db, clock) = try make()
        let serials = ["E00000000000001", "E00000000000002", "E00000000000003", "E00000000000004"]
        let g = try db.addPanelGroup(name: "AR-01", azimuth: 180, expectedCount: 4)
        src.lock.withLock { src.pvKW = 3.0; for sn in serials { src.panels[sn] = 0.25 } }
        await cycle(c, src, clock)
        try db.assignPanels(serials, to: g.id)
        func hot() throws -> Bool { try db.alerts(openOnly: true).contains { $0.code == "panel.hotspot" } }

        // Transient: +12 °C for 20 minutes (new report every 5 minutes), then normal.
        src.lock.withLock { src.heat["E00000000000004"] = 42 }
        for _ in 0..<4 { clock.advance(300); await cycle(c, src, clock) }
        XCTAssertFalse(try hot(), "a 20-minute heat tail is not a hot spot")
        src.lock.withLock { src.heat["E00000000000004"] = 30 }
        clock.advance(300); await cycle(c, src, clock)

        // Sustained: still hot after 30 minutes.
        src.lock.withLock { src.heat["E00000000000004"] = 42 }
        for _ in 0..<6 { clock.advance(300); await cycle(c, src, clock) }
        XCTAssertFalse(try hot())
        clock.advance(300); await cycle(c, src, clock)
        let a = try XCTUnwrap(db.alerts(openOnly: true).first { $0.code == "panel.hotspot" })
        XCTAssertEqual(a.params["panel"], "P04")
        XCTAssertEqual(a.params["delta"], "12.0")
    }

    func testPanelLowOutputAndOfflineAlerts() async throws {
        let (c, src, db, clock) = try make()
        src.lock.withLock {
            src.pvKW = 3.0 // daytime: > 5 % of the 6 kW rating
            src.panels = ["E00000000000001": 0.25, "E00000000000002": 0.26, "E00000000000003": 0.24, "E00000000000004": 0.10]
        }
        await cycle(c, src, clock)
        XCTAssertTrue(try db.alerts(openOnly: true).isEmpty) // low, but not yet for 30 minutes
        for _ in 0..<29 { clock.advance(60); await cycle(c, src, clock) }
        XCTAssertNil(try db.alerts(openOnly: true).first { $0.code == "panel.low_output" })
        // The fake meters never change: after 20 minutes that is a stale-meter warning.
        XCTAssertEqual(Set(try db.alerts(openOnly: true).filter { $0.code == "meter.stale" }.map { $0.params["meter"] }),
                       ["consumption", "production"])
        for _ in 0..<2 { clock.advance(60); await cycle(c, src, clock) }
        let low = try XCTUnwrap(db.alerts(openOnly: true).first { $0.code == "panel.low_output" })
        XCTAssertEqual(low.params["panel"], "P04")
        XCTAssertEqual(low.params["percent"], "41") // 0.10 / median 0.245
        XCTAssertEqual(low.params["threshold"], "70")

        // Recovery resolves it after the 5-minute debounce. A panel that stops reporting in daytime
        // is offline only after 30 minutes.
        src.lock.withLock { src.panels["E00000000000004"] = 0.25; src.frozen = ["E00000000000002"] }
        clock.advance(60); await cycle(c, src, clock)
        XCTAssertNotNil(try db.alerts(openOnly: true).first { $0.code == "panel.low_output" }?.clearingSince)
        for _ in 0..<5 { clock.advance(60); await cycle(c, src, clock) }
        XCTAssertNil(try db.alerts(openOnly: true).first { $0.code == "panel.low_output" })
        for _ in 0..<23 { clock.advance(60); await cycle(c, src, clock) }
        XCTAssertNil(try db.alerts(openOnly: true).first { $0.code == "panel.silent" })
        XCTAssertEqual(try PanelInventory.rows(db: db, config: c.config, now: clock.date)[1].status, "producing")
        for _ in 0..<3 { clock.advance(60); await cycle(c, src, clock) }
        let silent = try XCTUnwrap(db.alerts(openOnly: true).first { $0.code == "panel.silent" })
        XCTAssertEqual(silent.params["panel"], "P02")
        XCTAssertEqual(try PanelInventory.rows(db: db, config: c.config, now: clock.date)[1].status, "offline")
    }

    /// 12-14: 5 of 24 panels stopped at one moment. Fewer than half, but one gap: one alert from the
    /// first to the last of them.
    func testPanelsSilentTogetherAreOneAlert() async throws {
        let (c, src, db, clock) = try make()
        let serials = (1...8).map { "E0000000000000\($0)" }
        src.lock.withLock { src.pvKW = 3.0; for sn in serials { src.panels[sn] = 0.25 } }
        for _ in 0..<40 { clock.advance(60); await cycle(c, src, clock) }
        func silent(openOnly: Bool = true) throws -> [AlertRow] { try db.alerts(openOnly: openOnly).filter { $0.code == "panel.silent" } }
        src.lock.withLock { src.frozen = Set(serials.prefix(3)) }
        for _ in 0..<32 { clock.advance(60); await cycle(c, src, clock) }
        let a = try XCTUnwrap(silent().first)
        XCTAssertEqual(try silent().count, 1)
        XCTAssertNil(a.deviceSerial)
        XCTAssertEqual(a.params["count"], "3")
        XCTAssertEqual(a.params["panels"], "P01 P02 P03")
        // Two report again: still that alert, now about the last one.
        src.lock.withLock { src.frozen = [serials[2]] }
        for _ in 0..<10 { clock.advance(60); await cycle(c, src, clock) }
        XCTAssertEqual(try silent().map(\.id), [a.id])
        XCTAssertEqual(try silent().first?.params["panels"], "P03")
        src.lock.withLock { src.frozen = [] }
        for _ in 0..<8 { clock.advance(60); await cycle(c, src, clock) }
        XCTAssertTrue(try silent().isEmpty)
        XCTAssertEqual(try silent(openOnly: false).count, 1)
    }

    /// Late afternoon: big differences between panels are orientation / shading, not faults.
    func testLowOutputSuppressedAtLowSunAndResolved() async throws {
        let (c, src, db, clock) = try make()
        src.lock.withLock {
            src.pvKW = 3.0
            src.panels = ["E00000000000001": 0.25, "E00000000000002": 0.26, "E00000000000003": 0.24, "E00000000000004": 0.10]
        }
        for _ in 0..<62 { clock.advance(60); await cycle(c, src, clock) }
        XCTAssertNotNil(try db.alerts(openOnly: true).first { $0.code == "panel.low_output" })
        // 16:00 PST in November: the sun is below 20°. Same numbers, no judgement — the open alert
        // stays, and another panel going low raises none.
        clock.advance(2.9 * 3600)
        src.lock.withLock { src.panels["E00000000000003"] = 0.05 }
        await cycle(c, src, clock)
        XCTAssertEqual(try PanelInventory.rows(db: db, config: c.config, now: clock.date)[3].status, "producing")
        for _ in 0..<70 { clock.advance(60); await cycle(c, src, clock) }
        XCTAssertEqual(try db.alerts().filter { $0.code == "panel.low_output" }.map(\.deviceSerial), ["E00000000000004"])
        XCTAssertNil(try db.alerts(openOnly: true).first { $0.code == "panel.low_output" }?.clearingSince)
        // The next day at noon it is fine: resolved then.
        src.lock.withLock { src.panels["E00000000000003"] = 0.24; src.panels["E00000000000004"] = 0.25 }
        clock.advance(20 * 3600); let noon = clock.date
        for _ in 0..<7 { clock.advance(60); await cycle(c, src, clock) }
        let done = try XCTUnwrap(db.alerts().first { $0.code == "panel.low_output" })
        XCTAssertEqual(try XCTUnwrap(done.resolvedAt), Int64(noon.timeIntervalSince1970) + 60)
    }

    /// 0.11.32: a panel broken for days is one alert, muted until it recovers, through the nights, a
    /// restart of sunpulsed and a gateway outage. It ends when the panel reports, at whatever hour.
    func testBrokenPanelIsOneAlertForDays() async throws {
        var (c, src, db, clock) = try make()
        let serials = (1...6).map { "E0000000000000\($0)" }
        src.lock.withLock { src.pvKW = 3.0; for sn in serials { src.panels[sn] = 0.25 } }
        func run(minutes: Int, step: Double = 300) async {
            for _ in 0..<Int(Double(minutes) * 60 / step) { clock.advance(step); await cycle(c, src, clock) }
        }
        func silent() throws -> [AlertRow] { try db.alerts().filter { $0.code == "panel.silent" && $0.deviceSerial != nil } }
        /// From now to noon tomorrow: sun until 16:30, dark until 07:00.
        func night() async {
            await run(minutes: 270)
            src.lock.withLock { src.pvKW = 0; src.frozen = Set(serials) }
            await run(minutes: 870)
            src.lock.withLock { src.pvKW = 3.0; src.frozen = ["E00000000000002"] }
            await run(minutes: 300)
        }
        await run(minutes: 40)
        src.lock.withLock { src.frozen = ["E00000000000002"] }
        await run(minutes: 40)
        let a = try XCTUnwrap(silent().first)
        XCTAssertEqual(a.params["panel"], "P02")
        try db.muteAlert(id: a.id, kind: .untilRecovery, until: nil, at: clock.date)
        await night()
        c = Collector(source: src, db: db, config: c.config, clock: { [clock] in clock.date }) // an update restarts sunpulsed
        await c.evaluateAlerts(now: clock.date)
        src.lock.withLock { src.fail = true }; await run(minutes: 50)
        src.lock.withLock { src.fail = false }; await run(minutes: 60)
        // The others were missing during the outage: one alert under it, over with it.
        let gap = try db.alerts().filter { $0.code == "panel.silent" && $0.deviceSerial == nil }
        XCTAssertEqual(gap.count, 1)
        XCTAssertNotNil(gap.first?.parentID); XCTAssertNotNil(gap.first?.resolvedAt)
        await night()
        XCTAssertEqual(try silent().map(\.id), [a.id])
        var now = try XCTUnwrap(silent().first)
        XCTAssertNil(now.resolvedAt); XCTAssertNil(now.parentID)
        XCTAssertEqual(now.startedAt, a.startedAt)
        XCTAssertEqual(now.muteKind, "recovery")
        // Repaired; it reports for the first time after the panel rules' hours (16:15).
        src.lock.withLock { src.pvKW = 0.5 }
        while SolarClock.elevation(at: clock.date, latitude: 34.05, longitude: -118.24) > 6 { await run(minutes: 5) }
        XCTAssertFalse(AlertDaytime.contains(clock.date, latitude: 34.05, longitude: -118.24, timeZone: TimeZone(identifier: "America/Los_Angeles")!))
        src.lock.withLock { src.frozen = [] }
        await run(minutes: 15)
        now = try XCTUnwrap(silent().first)
        XCTAssertNotNil(now.resolvedAt)
        XCTAssertEqual(try silent().count, 1)
    }

    /// A restart of sunpulsed during an outage is no recovery: the same alert, from its beginning.
    func testRestartDuringAnOutageKeepsTheAlert() async throws {
        var (c, src, db, clock) = try make()
        await c.tick(.live)
        let began = Int64(clock.date.timeIntervalSince1970)
        src.lock.withLock { src.fail = true }
        for _ in 0..<20 { clock.advance(60); await c.tick(.live) }
        let a = try XCTUnwrap(db.alerts(openOnly: true).first { $0.code == "gateway.offline" })
        XCTAssertEqual(a.level, "critical")
        c = Collector(source: src, db: db, config: c.config, clock: { [clock] in clock.date })
        await c.evaluateAlerts(now: clock.date) // before the first poll
        for _ in 0..<20 { clock.advance(60); await c.tick(.live) }
        var all = try db.alerts().filter { $0.code == "gateway.offline" }
        XCTAssertEqual(all.map(\.id), [a.id])
        XCTAssertNil(all[0].resolvedAt)
        XCTAssertEqual(all[0].startedAt, began)
        XCTAssertEqual(all[0].params["minutes"], "40")
        // The first real data ends it.
        src.lock.withLock { src.fail = false }
        clock.advance(60); await c.tick(.live)
        all = try db.alerts().filter { $0.code == "gateway.offline" }
        XCTAssertEqual(all.map(\.resolvedAt), [Int64(clock.date.timeIntervalSince1970)])
    }

    /// Frozen meter readings: a restart or a night proves nothing, a change does.
    func testFrozenMeterStaysUntilItsReadingsChange() async throws {
        var (c, src, db, clock) = try make()
        func stale() throws -> [AlertRow] { try db.alerts().filter { $0.code == "meter.stale" } }
        for _ in 0..<6 { clock.advance(300); await cycle(c, src, clock) }
        XCTAssertEqual(try stale().count, 2)
        c = Collector(source: src, db: db, config: c.config, clock: { [clock] in clock.date })
        await c.evaluateAlerts(now: clock.date)
        for _ in 0..<120 { clock.advance(300); await cycle(c, src, clock) } // 10 hours, into the night
        XCTAssertEqual(try stale().count, 2)
        XCTAssertTrue(try stale().allSatisfy { $0.resolvedAt == nil && $0.clearingSince == nil })
        src.lock.withLock { src.imported += 1 } // the consumption meter only
        for _ in 0..<2 { clock.advance(300); await cycle(c, src, clock) }
        XCTAssertEqual(try db.alerts(openOnly: true).filter { $0.code == "meter.stale" }.map { $0.params["meter"] }, ["production"])
    }

    /// A joint that gets hot under load is cool at low output: that is no recovery. Normal at the
    /// output it was hot at is.
    func testHotspotRecoversOnlyUnderLoad() async throws {
        var (c, src, db, clock) = try make()
        let serials = (1...4).map { "E0000000000000\($0)" }, sick = "E00000000000004"
        let g = try db.addPanelGroup(name: "AR-01", azimuth: 180, expectedCount: 4)
        func set(kW: Double, heat: Double) { src.lock.withLock { src.pvKW = kW * 12; for sn in serials { src.panels[sn] = kW }; src.heat[sick] = heat } }
        func run(minutes: Int) async { for _ in 0..<(minutes / 5) { clock.advance(300); await cycle(c, src, clock) } }
        func hot() throws -> [AlertRow] { try db.alerts().filter { $0.code == "panel.hotspot" } }
        set(kW: 0.25, heat: 42)
        await cycle(c, src, clock)
        try db.assignPanels(serials, to: g.id)
        await run(minutes: 40)
        XCTAssertEqual(try hot().map(\.params["kw"]), ["0.250"])
        set(kW: 0.12, heat: 33); await run(minutes: 30)  // clouds
        c = Collector(source: src, db: db, config: c.config, clock: { [clock] in clock.date })
        await c.evaluateAlerts(now: clock.date)
        await run(minutes: 10)
        XCTAssertEqual(try hot().count, 1)
        XCTAssertNil(try hot()[0].resolvedAt); XCTAssertNil(try hot()[0].clearingSince)
        set(kW: 0.2, heat: 42); await run(minutes: 10)   // hot at less output: that is the new measure
        XCTAssertEqual(try hot().map(\.params["kw"]), ["0.200"])
        set(kW: 0.22, heat: 31); await run(minutes: 10)
        XCTAssertEqual(try hot().count, 1)
        XCTAssertNotNil(try hot()[0].resolvedAt)
    }

    /// Clouds, or a panel that stops reporting, say nothing about its output; a panel that can never be
    /// compared is outside the rule.
    func testLowOutputStaysWhileItCannotBeCompared() async throws {
        let (c, src, db, clock) = try make()
        let serials = (1...4).map { "E0000000000000\($0)" }, sick = "E00000000000004"
        let g = try db.addPanelGroup(name: "AR-01", azimuth: 180, expectedCount: 4)
        func set(_ kW: Double, _ low: Double) { src.lock.withLock { src.pvKW = kW * 12; for sn in serials { src.panels[sn] = sn == sick ? low : kW } } }
        func run(minutes: Int) async { for _ in 0..<(minutes / 5) { clock.advance(300); await cycle(c, src, clock) } }
        func low() throws -> [AlertRow] { try db.alerts().filter { $0.code == "panel.low_output" } }
        set(0.25, 0.1); await cycle(c, src, clock)
        try db.assignPanels(serials, to: g.id)
        await run(minutes: 40)
        XCTAssertEqual(try low().count, 1)
        set(0.02, 0.02); await run(minutes: 20)                    // clouds: under 15 % of the rating
        XCTAssertNil(try low()[0].resolvedAt)
        set(0.25, 0.1); src.lock.withLock { src.frozen = [sick] }  // silent
        await run(minutes: 45)
        XCTAssertNotNil(try db.alerts(openOnly: true).first { $0.code == "panel.silent" })
        XCTAssertNil(try low()[0].resolvedAt); XCTAssertNil(try low()[0].clearingSince)
        src.lock.withLock { src.frozen = [] }; await run(minutes: 10)
        XCTAssertEqual(try low().count, 1)
        XCTAssertNil(try low()[0].resolvedAt)
        try db.assignPanels([sick], to: nil); await run(minutes: 10)
        XCTAssertNotNil(try low()[0].resolvedAt)
    }

    /// Weak array (< 15 % of the rating): no low judgement either.
    func testLowOutputNeedsWorkingArray() async throws {
        let (c, src, db, clock) = try make()
        var config = c.config; config.ratedKW = 7.848
        await c.update(config: config)
        src.lock.withLock {
            src.pvKW = 0.9
            src.panels = ["E00000000000001": 0.30, "E00000000000002": 0.30, "E00000000000003": 0.25, "E00000000000004": 0.05]
        }
        for _ in 0..<62 { clock.advance(60); await cycle(c, src, clock) }
        XCTAssertNil(try db.alerts(openOnly: true).first { $0.code == "panel.low_output" }) // 0.9 kW < 15 % of 7.848
    }

    /// Once panels belong to arrays with an azimuth, they are compared within their orientation only.
    func testLowOutputComparesWithinOrientation() async throws {
        let (c, src, db, clock) = try make()
        var panels: [String: Double] = [:]
        for i in 1...4 { panels[String(format: "E%014d", i)] = 0.25 }       // south
        for i in 5...8 { panels[String(format: "E%014d", i)] = 0.08 }       // north: low, but normal for north
        src.lock.withLock { src.pvKW = 1.4; src.panels = panels }
        await cycle(c, src, clock)
        let s = try db.addPanelGroup(name: "S", azimuth: 180, tilt: 18, expectedCount: 4)
        let n = try db.addPanelGroup(name: "N", azimuth: 0, tilt: 18, expectedCount: 4)
        try db.assignPanels((1...4).map { String(format: "E%014d", $0) }, to: s.id)
        try db.assignPanels((5...8).map { String(format: "E%014d", $0) }, to: n.id)
        for _ in 0..<62 { clock.advance(60); await cycle(c, src, clock) }
        XCTAssertNil(try db.alerts(openOnly: true).first { $0.code == "panel.low_output" })
        // A north panel far below its north peers is still reported.
        src.lock.withLock { src.panels["E00000000000008"] = 0.02 }
        for _ in 0..<62 { clock.advance(60); await cycle(c, src, clock) }
        let low = try XCTUnwrap(db.alerts(openOnly: true).first { $0.code == "panel.low_output" })
        XCTAssertEqual(low.deviceSerial, "E00000000000008")
    }

    /// With a roof layout, panels compare within the facing of their array — no group assignment
    /// needed. A facing with fewer than 3 panels (east here) is never judged low.
    func testLowOutputComparesWithinRoofLayoutFacing() async throws {
        let (c, src, db, clock) = try make()
        func sn(_ i: Int) -> String { String(format: "E%014d", i) }
        var panels: [String: Double] = [:]
        for i in 1...6 { panels[sn(i)] = 0.25 }      // south
        for i in 7...9 { panels[sn(i)] = 0.08 }      // north: low against south, normal for north
        for i in 10...11 { panels[sn(i)] = 0.05 }    // east (2): never judged low
        src.lock.withLock { src.pvKW = 2.4; src.panels = panels }
        await cycle(c, src, clock)
        let slots = { (n: Int) in (0..<n).map { RoofLayout.Point(Double($0) * 40, 0) } }
        try db.setRoofLayout(RoofLayout(origin: .init(0, 0), pixelsPerMeter: 20, outline: [], ridges: [], eaveHeight: 2.8, ridgeHeight: 3.6,
                                        panelBaseHeight: 3, panelLength: 1.6, panelWidth: 1, tilt: 18,
                                        arrays: [.init(group: "AR-01", azimuth: 180, slots: slots(6)),
                                                 .init(group: "AR-05", azimuth: 0, slots: slots(3)),
                                                 .init(group: "AR-04", azimuth: 90, slots: slots(2))]))
        try db.setPanelOrientations((1...11).map { i in
            let (a, slot) = i <= 6 ? ("AR-01", i - 1) : i <= 9 ? ("AR-05", i - 7) : ("AR-04", i - 10)
            return PanelOrientation(serial: sn(i), probabilities: [0.25, 0.25, 0.25, 0.25], array: a, slot: slot)
        })
        XCTAssertEqual(try PanelInventory.orientationKeys(db: db)[sn(8)], "f3")
        for _ in 0..<62 { clock.advance(60); await cycle(c, src, clock) }
        XCTAssertNil(try db.alerts(openOnly: true).first { $0.code == "panel.low_output" })
        let rows = try PanelInventory.rows(db: db, config: c.config, now: clock.date)
        XCTAssertFalse(rows.contains { $0.status == "low" })
        // A north panel far below its north peers is still reported; an east one at 0 W is not "low".
        src.lock.withLock { src.panels[sn(9)] = 0.02; src.panels[sn(11)] = 0.0 }
        for _ in 0..<62 { clock.advance(60); await cycle(c, src, clock) }
        let lows = try db.alerts(openOnly: true).filter { $0.code == "panel.low_output" }
        XCTAssertEqual(lows.map(\.deviceSerial), [sn(9)])
    }

    func testNightKeepsInventoryAsSleeping() async throws {
        let (c, src, db, clock) = try make()
        src.lock.withLock { src.pvKW = 3.0; src.panels = ["E00000000000001": 0.25, "E00000000000002": 0.26] }
        for _ in 0..<5 { clock.advance(60); await cycle(c, src, clock) }
        // Sunset: site PV ~0 and the gateway stops listing the microinverters.
        src.lock.withLock { src.pvKW = 0.002; src.panels = [:] }
        for _ in 0..<120 { clock.advance(60); await cycle(c, src, clock) }
        let rows = try PanelInventory.rows(db: db, config: c.config, now: clock.date)
        XCTAssertEqual(rows.map(\.serial), ["E00000000000001", "E00000000000002"])
        XCTAssertEqual(rows.map(\.status), ["sleeping", "sleeping"])
        XCTAssertEqual(rows.map(\.acKW), [0, 0])
        XCTAssertEqual(rows.first?.dcVolts, 40) // last known reading kept
        XCTAssertEqual(rows.first?.lifetimeKWh, 100)
        XCTAssertTrue(try db.alerts(openOnly: true).filter { $0.code.hasPrefix("panel.") }.isEmpty)

        // Sunrise: daytime has not lasted 30 minutes yet, so unreported panels are still sleeping.
        src.lock.withLock { src.pvKW = 1.0 }
        for _ in 0..<10 { clock.advance(60); await cycle(c, src, clock) }
        XCTAssertEqual(try PanelInventory.rows(db: db, config: c.config, now: clock.date).map(\.status), ["sleeping", "sleeping"])
        for _ in 0..<25 { clock.advance(60); await cycle(c, src, clock) }
        XCTAssertEqual(try PanelInventory.rows(db: db, config: c.config, now: clock.date).map(\.status), ["offline", "offline"])
    }

    func testConfigDefaultsFromMinimalJSON() throws {
        let c = try JSONDecoder().decode(DaemonConfig.self, from: Data(#"{"host":"https://192.168.1.10"}"#.utf8))
        XCTAssertEqual(c.username, "ssm_owner")
        XCTAssertEqual(c.liveInterval, 20)
        XCTAssertEqual(c.deviceInterval, 300)
        XCTAssertEqual(c.gatewayInterval, 3600)
        XCTAssertEqual(c.requestTimeout, 30)
        XCTAssertEqual(c.apiHost, "127.0.0.1")
        XCTAssertEqual(c.apiPort, 8787)
        XCTAssertNil(c.certificateSHA256)
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(c), as: UTF8.self).lowercased().contains("password"))
    }

    func testPasswordPriorityEnvThenFileThenKeychain() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("sp-pw-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = PasswordFile.store(dir.appendingPathComponent("SunPulse/pvs-password"))
        let none = KeychainStore(service: "app.sunpulse.tests.none")
        // Nothing anywhere.
        XCTAssertNil(Secrets.pvsPassword(keychain: none, file: file, env: [:]))
        // File only.
        try file.write("from-file")
        XCTAssertEqual(Secrets.pvsPassword(keychain: none, file: file, env: [:]), "from-file")
        // Environment wins over the file; an empty variable is ignored.
        XCTAssertEqual(Secrets.pvsPassword(keychain: none, file: file, env: ["SUNPULSE_PVS_PASSWORD": "x"]), "x")
        XCTAssertEqual(Secrets.pvsPassword(keychain: none, file: file, env: ["SUNPULSE_PVS_PASSWORD": ""]), "from-file")
    }

    func testPasswordFileIsPrivate() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("sp-pw-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("SunPulse/pvs-password")
        try PasswordFile.store(url).write("abc")
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        XCTAssertEqual((attrs[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        let dirAttrs = try FileManager.default.attributesOfItem(atPath: url.deletingLastPathComponent().path)
        XCTAssertEqual((dirAttrs[.posixPermissions] as? NSNumber)?.intValue, 0o700)
        XCTAssertEqual(try PasswordFile.store(url).read(), "abc")
        // No temp files left behind by the atomic write.
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: url.deletingLastPathComponent().path), ["pvs-password"])
    }

    func testLaunchAgentPlist() throws {
        let p = LaunchAgent.plist(program: "/Applications/SunPulse.app/Contents/Helpers/sunpulsed")
        XCTAssertEqual(p["Label"] as? String, "app.sunpulse.sunpulsed")
        XCTAssertEqual(p["RunAtLoad"] as? Bool, true)
        XCTAssertEqual((p["KeepAlive"] as? [String: Bool])?["SuccessfulExit"], false)
        XCTAssertEqual(p["ThrottleInterval"] as? Int, 10)
        XCTAssertEqual(p["ProgramArguments"] as? [String],
                       ["/Applications/SunPulse.app/Contents/Helpers/sunpulsed", "--launchd"])
        XCTAssertNil(p["EnvironmentVariables"], "the password never goes into the plist")
        let b = LaunchAgent.plist(bundleProgram: "Contents/Helpers/sunpulsed")
        XCTAssertEqual(b["BundleProgram"] as? String, "Contents/Helpers/sunpulsed")
        XCTAssertEqual(b["ProgramArguments"] as? [String], ["sunpulsed", "--launchd"])
        // Valid XML plist that round-trips.
        let data = try LaunchAgent.plistData(program: "/x/sunpulsed")
        let back = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        XCTAssertEqual(back?["Label"] as? String, LaunchAgent.label)
        XCTAssertEqual(LaunchAgent.Exit.notConfigured.rawValue, 0, "missing password must not trigger KeepAlive restarts")
    }
}

final class APITests: XCTestCase {
    let token = "test-token"
    var auth: HTTPFields { [.authorization: "Bearer \(token)"] }

    func makeApp() async throws -> (some ApplicationProtocol, SunPulseDatabase) {
        let src = FakeSource(), clock = TestClock()
        let db = try SunPulseDatabase.inMemory(timeZone: TimeZone(identifier: "America/Los_Angeles")!)
        let c = Collector(source: src, db: db, config: DaemonConfig(host: "https://pvs.test"), clock: { clock.date })
        src.lock.withLock { src.panels = ["E00000000000001": 0.2]; src.now = clock.date }
        await c.tick(.devices)
        await c.tick(.live)
        src.lock.withLock { src.imported += 0.5 }
        clock.advance(10)
        src.lock.withLock { src.now = clock.date; src.panelLifetime += 0.2 }
        await c.tick(.devices) // new meter readings (the live poll uses the latest ones)
        await c.tick(.live)
        await c.tick(.gateway)
        try db.raiseAlert(AlertEvent(code: .panelSilent, level: .warning, deviceSerial: "E001",
                                     params: ["panel": "B6", "minutes": "47"], raisedAt: clock.date))
        let router = SunPulseAPI.router(db: db, collector: c, token: token, now: { clock.date.addingTimeInterval(1) })
        return (Application(router: router), db)
    }

    func json(_ r: TestResponse) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(buffer: r.body)) as? [String: Any])
    }

    func testAlertActionsAndRules() async throws {
        let (app, db) = try await makeApp()
        let id = try XCTUnwrap(db.alerts(openOnly: true).first?.id)
        try await app.test(.router) { client in
            try await client.execute(uri: "/api/v1/alerts/\(id)/ack", method: .post, headers: self.auth) { r in
                XCTAssertEqual(r.status, .ok)
                let d = try XCTUnwrap(try self.json(r)["data"] as? [String: Any])
                XCTAssertEqual(d["status"] as? String, "acknowledged")
            }
            var h = self.auth; h[.contentType] = "application/json"
            try await client.execute(uri: "/api/v1/alerts/\(id)/mute", method: .post, headers: h,
                                     body: ByteBuffer(string: #"{"kind":"recovery"}"#)) { r in
                let d = try XCTUnwrap(try self.json(r)["data"] as? [String: Any])
                XCTAssertEqual(d["muteKind"] as? String, "recovery")
            }
            try await client.execute(uri: "/api/v1/alerts/\(id)/mute", method: .post, headers: h,
                                     body: ByteBuffer(string: #"{"kind":"forever"}"#)) { XCTAssertEqual($0.status, .badRequest) }
            try await client.execute(uri: "/api/v1/alerts/\(id)/unmute", method: .post, headers: self.auth) { r in
                XCTAssertEqual(r.status, .ok)
            }
            try await client.execute(uri: "/api/v1/alerts/999/ack", method: .post, headers: self.auth) { XCTAssertEqual($0.status, .notFound) }
            try await client.execute(uri: "/api/v1/alerts?level=warning&code=panel.silent", method: .get, headers: self.auth) { r in
                XCTAssertEqual((try self.json(r)["data"] as? [Any])?.count, 1)
            }
            try await client.execute(uri: "/api/v1/alerts?level=critical", method: .get, headers: self.auth) { r in
                XCTAssertEqual((try self.json(r)["data"] as? [Any])?.count, 0)
            }
            try await client.execute(uri: "/api/v1/alerts/rules", method: .get, headers: self.auth) { r in
                let rules = try XCTUnwrap(try self.json(r)["data"] as? [[String: Any]])
                XCTAssertEqual(rules.count, AlertRule.all.count)
                XCTAssertEqual(rules.first { $0["id"] as? String == "gateway.offline" }?["min"] as? Double, 15)
            }
            try await client.execute(uri: "/api/v1/alerts/rules/panel.low_output", method: .put, headers: h,
                                     body: ByteBuffer(string: #"{"value":80,"min":45}"#)) { r in
                let rules = try XCTUnwrap(try self.json(r)["data"] as? [[String: Any]])
                let low = try XCTUnwrap(rules.first { $0["id"] as? String == "panel.low_output" })
                XCTAssertEqual(low["value"] as? Double, 80); XCTAssertEqual(low["min"] as? Double, 45)
            }
            try await client.execute(uri: "/api/v1/alerts/rules/nope", method: .put, headers: h,
                                     body: ByteBuffer(string: "{}")) { XCTAssertEqual($0.status, .notFound) }
        }
        XCTAssertEqual(SiteSettings(try db.settings()).panelLowPercent, 20)
    }

    func testRequiresBearerToken() async throws {
        let (app, _) = try await makeApp()
        try await app.test(.router) { client in
            try await client.execute(uri: "/api/v1/live", method: .get) { XCTAssertEqual($0.status, .unauthorized) }
            try await client.execute(uri: "/api/v1/live", method: .get,
                                     headers: [.authorization: "Bearer wrong"]) { XCTAssertEqual($0.status, .unauthorized) }
            try await client.execute(uri: "/api/v1/live", method: .get, headers: self.auth) { XCTAssertEqual($0.status, .ok) }
        }
    }

    func testRoutes() async throws {
        let (app, _) = try await makeApp()
        try await app.test(.router) { client in
            try await client.execute(uri: "/api/v1/status", method: .get, headers: self.auth) { r in
                let d = try XCTUnwrap(try self.json(r)["data"] as? [String: Any])
                XCTAssertEqual(d["online"] as? Bool, true)
                XCTAssertEqual(d["version"] as? String, SunPulseVersion.version)
            }
            try await client.execute(uri: "/api/v1/live", method: .get, headers: self.auth) { r in
                let d = try XCTUnwrap(try self.json(r)["data"] as? [String: Any])
                XCTAssertEqual(d["gridSource"] as? String, "meter")
                XCTAssertEqual(d["ts"] as? Int, 1_795_377_610)
            }
            try await client.execute(uri: "/api/v1/meters", method: .get, headers: self.auth) { r in
                XCTAssertEqual((try self.json(r)["data"] as? [[String: Any]])?.count, 2)
            }
            try await client.execute(uri: "/api/v1/inverters", method: .get, headers: self.auth) { r in
                let rows = try XCTUnwrap(try self.json(r)["data"] as? [[String: Any]])
                XCTAssertEqual(rows.count, 1)
                XCTAssertEqual(rows.first?["status"] as? String, "producing") // reporting 200 W just now
                XCTAssertNotNil(rows.first?["lastSeen"])
                XCTAssertEqual(try XCTUnwrap(rows.first?["todayKWh"] as? Double), 0.2, accuracy: 1e-6)
            }
            try await client.execute(uri: "/api/v1/inverters/E00000000000001/history", method: .get, headers: self.auth) { r in
                let d = try XCTUnwrap(try self.json(r)["data"] as? [String: Any])
                XCTAssertEqual((d["power"] as? [Any])?.count, 1)
                let daily = try XCTUnwrap(d["daily"] as? [[String: Any]])
                XCTAssertEqual(daily.first?["day"] as? String, "2026-11-22")
                XCTAssertEqual(try XCTUnwrap(daily.first?["kWh"] as? Double), 0.2, accuracy: 1e-6)
            }
            try await client.execute(uri: "/api/v1/gateway", method: .get, headers: self.auth) { r in
                let d = try XCTUnwrap(try self.json(r)["data"] as? [String: Any])
                XCTAssertEqual(d["softwareVersion"] as? String, "2025.10.20.61846")
            }
            try await client.execute(uri: "/api/v1/gateway/health?days=1", method: .get, headers: self.auth) { r in
                let rows = try XCTUnwrap(try self.json(r)["data"] as? [[String: Any]])
                XCTAssertEqual(rows.count, 1)
                XCTAssertEqual(rows.first?["cpuPercent"] as? Double, 66)
                XCTAssertEqual(rows.first?["uptimeSeconds"] as? Double, 3244.73)
            }
            try await client.execute(uri: "/api/v1/history/power?step=60", method: .get, headers: self.auth) { r in
                let pts = try XCTUnwrap(try self.json(r)["data"] as? [[String: Any]])
                XCTAssertEqual(pts.count, 1)
                XCTAssertEqual(pts.first?["samples"] as? Int, 2)
            }
            try await client.execute(uri: "/api/v1/history/energy?period=day", method: .get, headers: self.auth) { r in
                let rows = try XCTUnwrap(try self.json(r)["data"] as? [[String: Any]])
                XCTAssertEqual(rows.first?["period"] as? String, "2026-11-22")
                XCTAssertEqual(try XCTUnwrap(rows.first?["importedKWh"] as? Double), 0.5, accuracy: 1e-6)
            }
            try await client.execute(uri: "/api/v1/history/energy/slots", method: .get, headers: self.auth) { r in
                let rows = try XCTUnwrap(try self.json(r)["data"] as? [[String: Any]])
                XCTAssertEqual(rows.count, 1)
                XCTAssertEqual(rows.first?["slot"] as? Int, 1_795_377_600)
                XCTAssertEqual(try XCTUnwrap(rows.first?["importedKWh"] as? Double), 0.5, accuracy: 1e-6)
            }
            // One report at midday is not a full day: no suggestion yet.
            try await client.execute(uri: "/api/v1/panels/assignment", method: .get, headers: self.auth) { r in
                let d = try XCTUnwrap(try self.json(r)["data"] as? [String: Any])
                XCTAssertEqual(d["status"] as? String, "needsFullDay")
                XCTAssertEqual((d["panels"] as? [Any])?.count, 0)
            }
            try await client.execute(uri: "/api/v1/history/energy?period=week", method: .get, headers: self.auth) {
                XCTAssertEqual($0.status, .badRequest)
            }
            try await client.execute(uri: "/api/v1/alerts?open=true", method: .get, headers: self.auth) { r in
                let rows = try XCTUnwrap(try self.json(r)["data"] as? [[String: Any]])
                XCTAssertEqual(rows.first?["code"] as? String, "panel.silent")
                XCTAssertEqual(rows.first?["params"] as? [String: String], ["panel": "B6", "minutes": "47"])
                XCTAssertNil(rows.first?["message"]) // language-neutral
            }
        }
    }

    func testRateLimiterTokenBucket() async {
        let l = RateLimiter(perSecond: 10, burst: 3)
        let t = Date()
        for _ in 0..<3 { let ok = await l.allow(now: t); XCTAssertTrue(ok) }
        let over = await l.allow(now: t)
        XCTAssertFalse(over)
        let refilled = await l.allow(now: t.addingTimeInterval(0.1))
        XCTAssertTrue(refilled)
    }

    func testHistoryRangeCappedAndDownsampled() async throws {
        let (app, _) = try await makeApp()
        try await app.test(.router) { client in
            let to = 1_750_000_000
            try await client.execute(uri: "/api/v1/history/power?from=\(to - 400 * 86_400)&to=\(to)",
                                     method: .get, headers: self.auth) { XCTAssertEqual($0.status, .badRequest) }
            try await client.execute(uri: "/api/v1/history/power?from=\(to - 300 * 86_400)&to=\(to)&step=60",
                                     method: .get, headers: self.auth) { r in
                XCTAssertEqual(r.status, .ok)
                let d = try XCTUnwrap(try self.json(r)["data"] as? [[String: Any]])
                XCTAssertLessThanOrEqual(d.count, SunPulseAPI.maxPoints)
            }
        }
    }
}

final class TokenTests: XCTestCase {
    func testApiTokenUsesFileNotKeychainAfterMigration() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("sunpulse-daemon-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = TokenFile(url: dir.appendingPathComponent("api-token"))
        // A Keychain service that has no items: nothing to migrate, so a new token is generated.
        let kc = KeychainStore(service: "app.sunpulse.tests.none")
        let t1 = try Secrets.apiToken(file: file, keychain: kc)
        XCTAssertEqual(try file.read(), t1)
        XCTAssertEqual(try Secrets.apiToken(file: file, keychain: kc), t1)
    }
}

final class EffectiveConfigTests: XCTestCase {
    func testNeutralWithoutSettings() {
        let c = DaemonConfig.effective(bootstrap: nil, settings: SiteSettings(), observedMaxKW: nil)
        XCTAssertEqual(c.host, "")
        XCTAssertEqual(c.ratedKW, 1) // estimate floor until PV has been seen
        XCTAssertNil(c.latitude)
        XCTAssertEqual(c.apiPort, 8787)
    }

    func testSettingsWin() {
        var boot = DaemonConfig(host: "https://old.example"); boot.apiHost = "127.0.0.1"
        let s = SiteSettings([SiteSettings.Key.host: "https://pvs.example", SiteSettings.Key.ratedKW: "7.848",
                              SiteSettings.Key.liveInterval: "15", SiteSettings.Key.apiPort: "8790"])
        let c = DaemonConfig.effective(bootstrap: boot, settings: s, observedMaxKW: 5.2)
        XCTAssertEqual(c.host, "https://pvs.example")
        XCTAssertEqual(c.ratedKW, 7.848)
        XCTAssertEqual(c.liveInterval, 15)
        XCTAssertEqual(c.apiPort, 8790)
        XCTAssertEqual(DaemonConfig.effective(bootstrap: nil, settings: SiteSettings(), observedMaxKW: 5.2).ratedKW, 5.5)
    }

    func testRoofOffsetAndPreciseLocationFromSettings() {
        let s = SiteSettings([SiteSettings.Key.latitude: "34.1173", SiteSettings.Key.longitude: "-117.5393",
                              SiteSettings.Key.roofAzimuthOffset: "2"])
        let c = DaemonConfig.effective(bootstrap: nil, settings: s, observedMaxKW: nil)
        XCTAssertEqual(c.latitude, 34.1173); XCTAssertEqual(c.longitude, -117.5393)
        XCTAssertEqual(c.roofAzimuthOffset, 2)
        XCTAssertEqual(DaemonConfig.effective(bootstrap: nil, settings: SiteSettings(), observedMaxKW: nil).roofAzimuthOffset, 0)
    }

    func testRestartOnlyForSessionChanges() {
        let a = DaemonConfig(host: "https://pvs.example")
        var b = a; b.liveInterval = 30; b.ratedKW = 7.848
        XCTAssertFalse(b.needsRestart(comparedTo: a)) // applied live
        b.apiPort = 8790
        XCTAssertTrue(b.needsRestart(comparedTo: a))
        var h = a; h.host = "https://other.example"
        XCTAssertTrue(h.needsRestart(comparedTo: a))
    }
}

final class HistoryReportTests: XCTestCase {
    let la = TimeZone(identifier: "America/Los_Angeles")!

    /// Two local days of 10-minute samples (PV by day), then a week report and a day report.
    func testWeekAndDayReports() throws {
        let db = try SunPulseDatabase.inMemory(timeZone: la)
        let start = Date(timeIntervalSince1970: 1_795_334_400) // 2026-11-22 00:00 PST
        var pv = 100.0, imp = 50.0, exp = 20.0
        var prev: EnergyCounters?
        for i in 0..<(2 * 144) {
            let t = start.addingTimeInterval(Double(i) * 600)
            let hour = (Double(i % 144) / 6)
            let kw = hour > 7 && hour < 17 ? 3 * sin((hour - 7) / 10 * .pi) : 0
            pv += kw / 6; if kw > 1 { exp += (kw - 1) / 6 } else { imp += (1 - kw) / 6 }
            let c = EnergyCounters(time: t, pvKWh: pv, importedKWh: imp, exportedKWh: exp)
            try db.insertLive(SitePower(time: t, pvKW: kw, gridKW: 1 - kw, loadKW: 1, pvSource: .livedata, gridSource: .meter),
                              live: nil, counters: c)
            if let p = prev { try db.addEnergy(from: p, to: c) }
            prev = c
        }
        let now = start.addingTimeInterval(2 * 86_400 - 60)
        XCTAssertEqual(try db.summarizeFinishedDays(now: now), 1) // 11-22 finished, 11-23 is today
        XCTAssertEqual(try db.summarizeFinishedDays(now: now), 0) // idempotent

        let week = try HistoryReport.build(db: db, config: DaemonConfig(host: ""), period: .week, start: "2026-11-22", now: now)
        XCTAssertEqual(week.end, "2026-11-29")
        XCTAssertEqual(week.rows.map(\.period), ["2026-11-22", "2026-11-23"])
        XCTAssertEqual(week.peakKW ?? 0, 3, accuracy: 0.01)
        XCTAssertNotNil(week.bestDay)
        XCTAssertTrue(week.slots.isEmpty)

        let day = try HistoryReport.build(db: db, config: DaemonConfig(host: ""), period: .day, start: "2026-11-22", now: now)
        XCTAssertEqual(day.end, "2026-11-23")
        XCTAssertEqual(day.totals.pvKWh, week.rows[0].pvKWh, accuracy: 1e-9)
        XCTAssertLessThanOrEqual(day.power.count, 288)
        XCTAssertFalse(day.slots.isEmpty)
        // Compared with the previous day: 11-21 has no data, so no comparison.
        XCTAssertNil(day.comparison)
        let day2 = try HistoryReport.build(db: db, config: DaemonConfig(host: ""), period: .day, start: "2026-11-23", now: now)
        XCTAssertEqual(day2.comparison?.previousStart, "2026-11-22")
        XCTAssertEqual(day2.comparison?.current.pvKWh ?? 0, day2.comparison?.previous.pvKWh ?? -1, accuracy: 0.01)
        // 10:05 is compared with 10:05, although the slots hold whole quarters.
        let morning = try HistoryReport.build(db: db, config: DaemonConfig(host: ""), period: .day, start: "2026-11-23",
                                              now: start.addingTimeInterval(86_400 + 36_300))
        XCTAssertEqual(morning.comparison?.current.pvKWh ?? 0, morning.comparison?.previous.pvKWh ?? -1, accuracy: 0.01)
        // The records begin on 11-22: the week before and most of November have none, so no "+1282 %".
        XCTAssertNil(week.comparison)
        XCTAssertNil(try HistoryReport.build(db: db, config: DaemonConfig(host: ""), period: .month, start: "2026-12-01",
                                             now: start.addingTimeInterval(12 * 86_400)).comparison)
        // The app's model decodes what the daemon sends.
        let api = try JSONDecoder().decode(APIHistory.self, from: JSONEncoder().encode(day))
        XCTAssertEqual(api.slots.count, day.slots.count)
        XCTAssertEqual(api.totals.pvKWh, day.totals.pvKWh, accuracy: 1e-9)
        let w = try JSONDecoder().decode(APIHistory.self, from: JSONEncoder().encode(week))
        XCTAssertEqual(w.rows.count, 2)

        // Clear-sky expected days: only from the first day with data through today, never future days.
        _ = try db.addPanelGroup(name: "S", orientation: "S", azimuth: 180, tilt: 20, expectedCount: 10)
        let month = try HistoryReport.build(db: db, config: DaemonConfig(host: ""), period: .month, start: "2026-11-01", now: now)
        XCTAssertEqual(month.expected.map(\.day), ["2026-11-22", "2026-11-23"])
    }
}

final class ThermalAndPollTests: XCTestCase {
    let token = "test-token"

    func testInverterHistoryCarriesHeatsinkAndPollWakes() async throws {
        let src = FakeSource(), clock = TestClock()
        let db = try SunPulseDatabase.inMemory(timeZone: TimeZone(identifier: "America/Los_Angeles")!)
        let c = Collector(source: src, db: db, config: DaemonConfig(host: "https://pvs.test"), clock: { clock.date })
        src.lock.withLock { src.panels = ["E00000000000001": 0.2]; src.now = clock.date }
        await c.tick(.devices)
        let router = SunPulseAPI.router(db: db, collector: c, token: token, now: { clock.date.addingTimeInterval(1) })
        let app = Application(router: router)
        let from = Int(clock.date.timeIntervalSince1970) - 3600, to = from + 7200
        try await app.test(.router) { client in
            try await client.execute(uri: "/api/v1/history/inverter?serial=E00000000000001&from=\(from)&to=\(to)", method: .get,
                                     headers: [.authorization: "Bearer \(self.token)"]) { r in
                let rows = try XCTUnwrap((try JSONSerialization.jsonObject(with: Data(buffer: r.body)) as? [String: Any])?["data"] as? [[String: Any]])
                XCTAssertEqual(rows.count, 1)
                XCTAssertEqual(rows.first?["heatsinkC"] as? Double, 30)
            }
            try await client.execute(uri: "/api/v1/poll", method: .post, headers: [.authorization: "Bearer \(self.token)"]) { r in
                XCTAssertEqual(r.status, .ok)
            }
            try await client.execute(uri: "/api/v1/poll", method: .post) { XCTAssertEqual($0.status, .unauthorized) }
        }
    }

    func testAlarmWakesEarly() async {
        let alarm = Alarm()
        let start = Date()
        async let slept: Void = alarm.sleep(60)
        try? await Task.sleep(nanoseconds: 100_000_000)
        alarm.wakeAll()
        await slept
        XCTAssertLessThan(Date().timeIntervalSince(start), 5)
    }
}
