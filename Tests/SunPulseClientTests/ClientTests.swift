import XCTest
@testable import SunPulseClient

final class ClientTests: XCTestCase {
    /// Shapes as served by sunpulsed for the real PV-only PVS6 (nil fields are omitted).
    func testDecodesAPIResponses() throws {
        let status: APIStatus? = try SunPulseAPIClient.decode(Data("""
            {"data":{"startedAt":1795406470,"online":true,
             "live":{"lastSuccess":1795406519,"lastAttempt":1795406519,"consecutiveFailures":0},
             "devices":{"lastSuccess":1795406475,"lastAttempt":1795406475,"consecutiveFailures":0},
             "gateway":{"lastAttempt":1795406475,"lastError":"timeout","consecutiveFailures":1}}}
            """.utf8))
        XCTAssertEqual(status?.online, true)
        XCTAssertEqual(status?.gateway.lastError, "timeout")
        XCTAssertNil(status?.version) // older daemon
        let newer: APIStatus? = try SunPulseAPIClient.decode(Data("""
            {"data":{"startedAt":1,"online":false,"version":"0.3.0",
             "live":{"consecutiveFailures":0},"devices":{"consecutiveFailures":0},"gateway":{"consecutiveFailures":0}}}
            """.utf8))
        XCTAssertEqual(newer?.version, "0.3.0")

        let live: APILive? = try SunPulseAPIClient.decode(Data("""
            {"data":{"ts":1795406519,"pvKW":0,"gridKW":1.603896,"loadKW":1.603896,"pvSource":"livedata",
             "gridSource":"meter","pvLifetimeKWh":12345.67,"importedLifetimeKWh":10000.5,
             "exportedLifetimeKWh":11000.0}}
            """.utf8))
        XCTAssertEqual(live?.gridSource, "meter")
        XCTAssertEqual(live?.importKW, 1.603896)
        XCTAssertEqual(live?.exportKW, 0)
        XCTAssertNil(live?.soc)

        let empty: APILive? = try SunPulseAPIClient.decode(Data(#"{"data":null}"#.utf8))
        XCTAssertNil(empty)

        let meters: [APIMeter] = try SunPulseAPIClient.decode(Data("""
            {"data":[{"ts":1795406475,"serial":"PVS6M00000001c","kind":"consumption","measuredAt":1795391100,
              "totalKW":1.248261,"importedKWh":10000.4,"exportedKWh":11000.0,"netKWh":-1000.6},
             {"ts":1795406475,"serial":"PVS6M00000001p","kind":"production","totalKW":0.003184,"netKWh":12345.67}]}
            """.utf8))
        XCTAssertEqual(meters.map(\.kind), ["consumption", "production"])

        let gw: APIGateway? = try SunPulseAPIClient.decode(Data("""
            {"data":{"ts":1795406475,"model":"PVS6","softwareVersion":"2025.10.20.61846","hardwareVersion":"6.02",
             "uptimeSeconds":4779.3,"cpuPercent":12,"ramPercent":6,"flashPercent":73,"flashWearPercent":50}}
            """.utf8))
        XCTAssertEqual(gw?.flashWearPercent, 50)

        let energy: [APIEnergy] = try SunPulseAPIClient.decode(Data("""
            {"data":[{"period":"2026-11-22","pvKWh":0,"importedKWh":0.0996,"exportedKWh":0,"loadKWh":0.0996}]}
            """.utf8))
        XCTAssertEqual(energy.first?.period, "2026-11-22")

        let alerts: [APIAlert] = try SunPulseAPIClient.decode(Data("""
            {"data":[{"id":1,"code":"gateway.offline","level":"critical","params":{"minutes":"5"},"raisedAt":1795406000}]}
            """.utf8))
        XCTAssertEqual(alerts.first?.params, ["minutes": "5"])
        XCTAssertNil(alerts.first?.resolvedAt)

        let points: [APIPowerPoint] = try SunPulseAPIClient.decode(Data("""
            {"data":[{"ts":1795406400,"pvKW":0,"gridKW":1.6,"loadKW":1.6,"samples":12}]}
            """.utf8))
        XCTAssertEqual(points.first?.samples, 12)
    }

    func testDecodingErrorIsReported() {
        XCTAssertThrowsError(try SunPulseAPIClient.decode(Data("{}".utf8)) as APILive?) { e in
            guard case APIClientError.decoding = e else { return XCTFail("\(e)") }
        }
    }

    func testMissingTokenAndUnreachable() async {
        let noToken = SunPulseAPIClient(baseURL: URL(string: "http://127.0.0.1:9")!, token: nil)
        do { _ = try await noToken.live(); XCTFail() } catch { XCTAssertEqual(error as? APIClientError, .missingToken) }
        let closed = SunPulseAPIClient(baseURL: URL(string: "http://127.0.0.1:9")!, token: "t")
        do { _ = try await closed.live(); XCTFail() } catch { XCTAssertEqual(error as? APIClientError, .unreachable) }
    }

    func testRatios() throws {
        // 20 kWh solar, 6 exported, 4 imported → load 18
        let e = APIEnergy(period: "d", pvKWh: 20, importedKWh: 4, exportedKWh: 6, loadKWh: 18)
        XCTAssertEqual(try XCTUnwrap(EnergyRatios.selfConsumption(e)), 0.7, accuracy: 1e-9)   // 14 / 20
        XCTAssertEqual(try XCTUnwrap(EnergyRatios.selfSufficiency(e)), 14.0 / 18, accuracy: 1e-9)
        XCTAssertEqual(EnergyRatios.netGrid(e), -2)

        // Night: no production → self-consumption undefined, self-sufficiency 0
        let night = APIEnergy(period: "d", pvKWh: 0, importedKWh: 0.1, exportedKWh: 0, loadKWh: 0.1)
        XCTAssertNil(EnergyRatios.selfConsumption(night))
        XCTAssertEqual(EnergyRatios.selfSufficiency(night), 0)
        XCTAssertNil(EnergyRatios.selfSufficiency(APIEnergy(period: "d", pvKWh: 0, importedKWh: 0, exportedKWh: 0, loadKWh: 0)))

        let exporting = APILive(ts: 0, pvKW: 5, gridKW: -2, loadKW: 3)
        XCTAssertEqual(exporting.solarToHomeKW, 3)
        XCTAssertEqual(EnergyRatios.solarShareNow(exporting), 1)
        let mixed = APILive(ts: 0, pvKW: 1, gridKW: 1, loadKW: 2)
        XCTAssertEqual(EnergyRatios.solarShareNow(mixed), 0.5)
    }

    func testLocalDay() {
        let la = TimeZone(identifier: "America/Los_Angeles")!
        XCTAssertEqual(LocalDay.string(Date(timeIntervalSince1970: 1_795_406_519), timeZone: la), "2026-11-22")
    }

    /// Every L("key") used by the app exists in its String Catalog with zh-Hans and en text.
    func testAppStringCatalogIsComplete() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources/SunPulseApp")
        let catalog = try JSONSerialization.jsonObject(with: Data(contentsOf: root.appendingPathComponent("Resources/Localizable.xcstrings"))) as? [String: Any]
        let strings = try XCTUnwrap(catalog?["strings"] as? [String: [String: Any]])
        let regex = try NSRegularExpression(pattern: #"L\("([A-Za-z0-9_.]+)"\)"#)
        var used = Set<String>()
        for file in try FileManager.default.contentsOfDirectory(atPath: root.path) where file.hasSuffix(".swift") {
            let src = try String(contentsOf: root.appendingPathComponent(file), encoding: .utf8)
            for m in regex.matches(in: src, range: NSRange(src.startIndex..., in: src)) {
                used.insert(String(src[Range(m.range(at: 1), in: src)!]))
            }
        }
        XCTAssertGreaterThan(used.count, 50)
        for key in used {
            let locs = strings[key]?["localizations"] as? [String: Any]
            XCTAssertNotNil(locs?["zh-Hans"], "missing zh-Hans: \(key)")
            XCTAssertNotNil(locs?["en"], "missing en: \(key)")
        }
    }

    func testGatewayHealthRestartsAndDecoding() throws {
        let json = #"[{"ts":0,"uptimeSeconds":5000,"cpuPercent":31,"ramPercent":6,"flashPercent":73},{"ts":3600,"uptimeSeconds":200},{"ts":7200,"uptimeSeconds":3800,"flashWearPercent":50}]"#
        let rows = try JSONDecoder().decode([APIGatewayHealth].self, from: Data(json.utf8))
        XCTAssertNil(rows[1].cpuPercent)
        XCTAssertEqual(APIGatewayHealth.restarts(rows).map(\.ts), [3600])
        XCTAssertTrue(APIGatewayHealth.restarts([rows[0]]).isEmpty)
    }
}

/// 0.11.18: day boundaries follow the site's time zone, and DST days have 23 / 25 hours.
final class LocalDayTests: XCTestCase {
    func testSiteZoneDrivesDayBoundaries() {
        let saved = NSTimeZone.default
        defer { NSTimeZone.default = saved }
        let t = Date(timeIntervalSince1970: 1_795_752_000) // 2026-11-27 04:00 UTC
        LocalDay.use(TimeZone(identifier: "America/Los_Angeles")!)
        XCTAssertEqual(LocalDay.string(t), "2026-11-26")
        LocalDay.use(TimeZone(identifier: "Asia/Shanghai")!)
        XCTAssertEqual(LocalDay.string(t), "2026-11-27")
        XCTAssertEqual(Calendar.current.timeZone.identifier, "Asia/Shanghai")
        XCTAssertEqual(ReplayDays(timestamps: [], now: t).today, "2026-11-27")
    }

    func testDSTDaysHave23And25Hours() {
        let la = TimeZone(identifier: "America/Los_Angeles")!
        var cal = Calendar(identifier: .gregorian); cal.timeZone = la
        let spring = cal.date(from: DateComponents(year: 2026, month: 3, day: 8, hour: 12))!
        let fall = cal.date(from: DateComponents(year: 2026, month: 11, day: 1, hour: 12))!
        let normal = cal.date(from: DateComponents(year: 2026, month: 11, day: 27, hour: 12))!
        XCTAssertEqual(LocalDay.hours(spring, timeZone: la).count, 23)
        XCTAssertEqual(LocalDay.hours(fall, timeZone: la).count, 25)
        XCTAssertEqual(LocalDay.hours(normal, timeZone: la).count, 24)
        XCTAssertEqual(LocalDay.end(normal, timeZone: la).timeIntervalSince(LocalDay.start(normal, timeZone: la)), 86_400)
    }
}
