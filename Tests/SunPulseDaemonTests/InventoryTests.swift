import XCTest
@testable import SunPulseDaemon

final class InventoryTests: XCTestCase {
    func testVarsSummaryMasksSerialsAndDropsSecrets() {
        let vars: [String: Any] = [
            "/sys/devices/inverter/0/sn": "E00121234567890",
            "/sys/devices/inverter/0/p3phsumKw": 0.0,
            "/sys/devices/inverter/1/sn": "E00121234560001",
            "/sys/devices/inverter/1/p3phsumKw": 0.0,
            "/sys/info/wpa_key": "hunter2", "/sys/info/ssid": "home", "/sys/info/api_secret": "x",
        ]
        let s = InventoryProbe.summarize(vars: vars, status: 200)
        XCTAssertEqual(s["count"] as? Int, 4)
        XCTAssertEqual(s["indexedDevices"] as? Int, 2)
        XCTAssertEqual((s["names"] as? [String: Int])?["/sys/devices/inverter/*/sn"], 2)
        XCTAssertEqual(s["serials"] as? [String], ["•••••••••••0001", "•••••••••••7890"])
        let text = String(describing: s)
        XCTAssertFalse(text.contains("hunter2") || text.contains("wpa_key") || text.contains("ssid") || text.contains("1234567890"))
    }

    func testDeviceListSummary() throws {
        let body = try JSONSerialization.data(withJSONObject: ["result": "succeed", "devices": [
            ["DEVICE_TYPE": "PVS", "SERIAL": "ZT01234567890", "dl_wpa_key": "k"],
            ["DEVICE_TYPE": "Inverter", "SERIAL": "E00121234567890", "STATE": "error", "STATEDESCR": "Error"],
            ["DEVICE_TYPE": "Inverter", "SERIAL": "E00121234560001", "STATE": "working"],
        ]])
        let s = InventoryProbe.summarize(body: body, status: 200)
        XCTAssertEqual(s["inverterCount"] as? Int, 2)
        XCTAssertEqual((s["deviceTypes"] as? [String: Int])?["PVS"], 1)
        XCTAssertFalse(String(describing: s).contains("1234567890"))
        let verdict = InventoryProbe.verdict(vars: [:], endpoints: ["dl_cgi DeviceList": s])
        XCTAssertTrue(verdict.contains("dl_cgi DeviceList (2)"))
    }

    func testScrub() {
        let out = InventoryProbe.scrub(["a": ["serial": "ABCDEFGH", "password": "p", "n": 1]]) as? [String: Any]
        let inner = out?["a"] as? [String: Any]
        XCTAssertEqual(inner?["serial"] as? String, "••••EFGH")
        XCTAssertNil(inner?["password"])
        XCTAssertEqual(inner?["n"] as? Int, 1)
    }

    func testNonJSONErrorBodyIsShortAndMasked() {
        let s = InventoryProbe.summarize(body: Data("404 not found for E00121234567890".utf8), status: 404)
        XCTAssertEqual(s["status"] as? Int, 404)
        XCTAssertFalse((s["body"] as? String ?? "").contains("1234567890"))
    }
}
