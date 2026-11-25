import XCTest
@testable import SunPulseKit

final class VarserverParserTests: XCTestCase {

    private func fixture(_ name: String) throws -> [String: Any] {
        let url = try XCTUnwrap(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures"))
        return try VarserverParser.decodeObject(Data(contentsOf: url))
    }

    func testLiveData() throws {
        let live = try XCTUnwrap(VarserverParser.liveData(from: fixture("livedata")))
        XCTAssertEqual(live.time, Date(timeIntervalSince1970: 1_751_083_263))
        XCTAssertEqual(live.pvKW, 0.015622, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(live.netKW), 0.674694, accuracy: 1e-9)
        XCTAssertFalse(live.isExporting)
        XCTAssertEqual(try XCTUnwrap(live.loadKW), 1.876316, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(live.soc), 0.86, accuracy: 1e-9)
        XCTAssertEqual(live.midState, "2")
    }

    func testMetersFromJSONBlobs() throws {
        let meters = VarserverParser.meters(from: try fixture("meters_blob"))
        XCTAssertEqual(meters.count, 2)
        XCTAssertEqual(meters[0].kind, .production)
        XCTAssertEqual(meters[1].kind, .consumption)
        XCTAssertEqual(try XCTUnwrap(meters[1].importedKWh), 2222.22, accuracy: 1e-6)
        XCTAssertEqual(try XCTUnwrap(meters[1].exportedKWh), 1111.11, accuracy: 1e-6)
        XCTAssertEqual(try XCTUnwrap(meters[1].l1nVolts), 124.040031, accuracy: 1e-6)
        XCTAssertNotNil(meters[0].measuredAt)
    }

    func testInvertersFromBlobsIncludingStringEncodedBlob() throws {
        let inv = VarserverParser.inverters(from: try fixture("inverters_blob"))
        XCTAssertEqual(inv.map(\.serial), ["E00100000000001", "E00100000000002"])
        XCTAssertEqual(try XCTUnwrap(inv[1].dcVolts), 13.09, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(inv[0].lifetimeKWh), 686.5164, accuracy: 1e-9)
    }

    func testInvertersFromPerFieldVariablesSortedNumerically() throws {
        let inv = VarserverParser.inverters(from: try fixture("inverters_fields"))
        XCTAssertEqual(inv.map(\.serial), ["E00100000000003", "E00100000000004", "E00100000000005"])
        XCTAssertEqual(inv[0].acKW, 0.2412, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(inv[0].heatsinkC), 41)
        XCTAssertEqual(inv[0].measuredAt, Date(timeIntervalSince1970: 1_751_135_700))
    }

    func testGatewayFlashWearHex() {
        let g = VarserverParser.gateway(from: ["/sys/info/sw_rev": "2025.06.24.61840",
                                               "/sys/info/cpu_usage": "18",
                                               "/sys/pvs/flashwear_type_b": "0x02"])
        XCTAssertEqual(g.softwareVersion, "2025.06.24.61840")
        XCTAssertEqual(g.cpuPercent, 18)
        XCTAssertEqual(g.flashWearPercent, 20)
    }

    func testCertificateAlertMessage() {
        let a = AlertEvent(code: .gatewayCertificate, level: .critical, params: ["expected": "5b75da7f", "actual": "ab02dd47"])
        XCTAssertTrue(a.message(locale: Locale(identifier: "zh-Hans")).hasPrefix("网关证书与已固定的不一致（已固定 5b75da7f…，收到 ab02dd47…）"))
        XCTAssertTrue(a.message(locale: Locale(identifier: "en")).hasPrefix("Gateway certificate differs from the pinned one"))
    }

    func testAlertMessagesAreLocalized() {
        let a = AlertEvent(code: .panelSilent, level: .warning, params: ["panel": "B6", "minutes": "47"])
        XCTAssertFalse(a.message().isEmpty)
        XCTAssertEqual(a.message(locale: Locale(identifier: "zh-Hans")), "面板 B6 已 47 分钟没有报文")
        XCTAssertEqual(a.message(locale: Locale(identifier: "zh_CN")), "面板 B6 已 47 分钟没有报文")
        XCTAssertEqual(a.message(locale: Locale(identifier: "en")), "Panel B6 has not reported for 47 min")
        XCTAssertEqual(a.message(locale: Locale(identifier: "en_US")), "Panel B6 has not reported for 47 min")
        let low = AlertEvent(code: .panelLowOutput, level: .warning,
                             params: ["panel": "C3", "percent": "62", "threshold": "70"])
        XCTAssertEqual(low.message(locale: Locale(identifier: "en")),
                       "Panel C3 is at 62% of its facing's median (threshold 70%)")
        XCTAssertEqual(AlertEvent(code: .gatewayFlashWear, level: .info, params: ["percent": "80"])
                        .message(locale: Locale(identifier: "zh-Hans")), "网关闪存磨损已达 80%")
    }

    func testEveryAlertCodeIsTranslatedInEveryLanguage() {
        XCTAssertEqual(AlertEvent.supportedLanguages, ["en", "zh-Hans"])
        let params = ["panel": "A1", "minutes": "5", "percent": "50", "threshold": "70"]
        for lang in AlertEvent.supportedLanguages {
            for code in AlertEvent.Code.allCases {
                let msg = AlertEvent(code: code, level: .info, params: params)
                    .message(locale: Locale(identifier: lang))
                XCTAssertFalse(msg.hasPrefix("alert."), "\(code) untranslated in \(lang): \(msg)")
            }
        }
    }

    func testNaNValuesBecomeNil() throws {
        let vars: [String: Any] = ["/sys/livedata/pv_p": "0.42", "/sys/livedata/net_p": "-0.1",
                                   "/sys/livedata/soc": "nan", "/sys/livedata/ess_p": "NaN",
                                   "/sys/livedata/ess_en": "inf"]
        let live = try XCTUnwrap(VarserverParser.liveData(from: vars))
        XCTAssertEqual(live.pvKW, 0.42, accuracy: 1e-9)
        XCTAssertNil(live.soc)
        XCTAssertNil(live.essKW)
        XCTAssertNil(live.essLifetimeKWh)
        XCTAssertNil(VarserverParser.liveData(from: ["/sys/livedata/pv_p": "nan", "/sys/livedata/net_p": "1"]))
    }

    /// Shape seen on a real PV-only PVS6 (fw 2025.10.20): net/site_load/ess/soc are "nan".
    func testPVOnlyLiveDataKeepsProduction() throws {
        let vars: [String: Any] = ["/sys/livedata/pv_p": "0.000000", "/sys/livedata/pv_en": "12345.67",
                                   "/sys/livedata/net_p": "nan", "/sys/livedata/net_en": "nan",
                                   "/sys/livedata/site_load_p": "nan", "/sys/livedata/site_load_en": "nan",
                                   "/sys/livedata/ess_p": "nan", "/sys/livedata/soc": "nan",
                                   "/sys/livedata/midstate": "0", "/sys/livedata/time": "1795390157"]
        let live = try XCTUnwrap(VarserverParser.liveData(from: vars))
        XCTAssertEqual(live.pvKW, 0)
        XCTAssertEqual(try XCTUnwrap(live.pvLifetimeKWh), 12345.67, accuracy: 1e-6)
        XCTAssertNil(live.netKW)
        XCTAssertNil(live.loadKW)
        XCTAssertFalse(live.isExporting)
        XCTAssertNil(VarserverParser.double(NSNumber(value: Double.nan)))
    }

    /// Health fields the firmware does not have stay nil (never 0); wpa_key / ssid are never read.
    func testGatewayHealthFieldsMissing() {
        let g = VarserverParser.gateway(from: ["/sys/info/sw_rev": "2025.10.20.61846", "/sys/info/uptime": "3102.02",
                                               "/sys/info/cpu_usage": "nan", "/sys/info/flash_usage": 73])
        XCTAssertEqual(g.uptimeSeconds, 3102.02)
        XCTAssertNil(g.cpuPercent)
        XCTAssertNil(g.ramPercent)
        XCTAssertEqual(g.flashPercent, 73)
        XCTAssertNil(g.flashWearPercent)
        let full = VarserverParser.gateway(from: ["/sys/info/uptime": 10, "/sys/info/cpu_usage": "31.0",
                                                  "/sys/info/ram_usage": "6", "/sys/info/flash_usage": "73",
                                                  "/sys/pvs/flashwear_type_b": "0x05"])
        XCTAssertEqual(full.cpuPercent, 31); XCTAssertEqual(full.ramPercent, 6); XCTAssertEqual(full.flashWearPercent, 50)
        XCTAssertTrue(PVSClient.redactedVariables.isSuperset(of: ["/sys/info/wpa_key", "/sys/info/ssid"]))
    }
}
