import XCTest
@testable import SunPulseKit

final class LaunchAgentRepairTests: XCTestCase {
    // Shape of `launchctl print` after the app bundle was replaced (values from the 22:35 incident).
    let stale = """
    gui/501/app.sunpulse.sunpulsed = {
    \tstate = spawn scheduled
    \tprogram identifier = Contents/Helpers/sunpulsed (mode: 2)
    \tparent bundle identifier = app.sunpulse
    \tparent bundle version = 202611222213
    \tlast exit code = 78: EX_CONFIG
    }
    """

    func testParsesStaleRegistration() {
        XCTAssertEqual(LaunchAgent.printField("parent bundle version", in: stale), "202611222213")
        XCTAssertEqual(LaunchAgent.printField("last exit code", in: stale), "78: EX_CONFIG")
        XCTAssertNil(LaunchAgent.printField("pid", in: stale))
    }

    func testNeedsReregistration() {
        XCTAssertTrue(LaunchAgent.needsReregistration(lastExit: 78, registeredBuild: "202611222231", appBuild: "202611222231"))
        XCTAssertTrue(LaunchAgent.needsReregistration(lastExit: nil, registeredBuild: "202611222213", appBuild: "202611222231"))
        XCTAssertFalse(LaunchAgent.needsReregistration(lastExit: 0, registeredBuild: "202611222231", appBuild: "202611222231"))
        XCTAssertFalse(LaunchAgent.needsReregistration(lastExit: 1, registeredBuild: nil, appBuild: "202611222231"))
    }
}

final class SiteSettingsTests: XCTestCase {
    func testNeutralDefaults() {
        let s = SiteSettings()
        XCTAssertNil(s.host)
        XCTAssertNil(s.ratedKW)
        XCTAssertNil(s.latitude)
        XCTAssertFalse(s.isConfigured)
        XCTAssertEqual(s.apiPort, 8787)
        XCTAssertEqual(s.liveInterval, 20)
        XCTAssertEqual(s.deviceInterval, 300)
        XCTAssertEqual(s.gatewayInterval, 3600)
        XCTAssertEqual(s.probeCapMinutes, 5)
    }

    func testConfigured() {
        let s = SiteSettings([SiteSettings.Key.host: "pvs.example", SiteSettings.Key.passwordSet: "1",
                              SiteSettings.Key.ratedKW: "7.848"])
        XCTAssertTrue(s.isConfigured)
        XCTAssertEqual(s.ratedKW, 7.848)
        XCTAssertFalse(SiteSettings([SiteSettings.Key.host: "pvs.example"]).isConfigured)
    }

    func testClamping() {
        let s = SiteSettings([SiteSettings.Key.liveInterval: "0.5", SiteSettings.Key.apiPort: "80",
                              SiteSettings.Key.latitude: "123", SiteSettings.Key.ratedKW: "-1"])
        XCTAssertEqual(s.liveInterval, 15) // 10 s is no longer allowed
        XCTAssertEqual(s.apiPort, 8787)
        let p = SiteSettings([SiteSettings.Key.deviceInterval: "60", SiteSettings.Key.gatewayInterval: "300",
                              SiteSettings.Key.probeCapMinutes: "1"])
        XCTAssertEqual(p.deviceInterval, 300)
        XCTAssertEqual(p.gatewayInterval, 3600)
        XCTAssertEqual(p.probeCapMinutes, 2)
        // Slower choices are kept.
        let slow = SiteSettings([SiteSettings.Key.liveInterval: "60", SiteSettings.Key.deviceInterval: "900"])
        XCTAssertEqual(slow.liveInterval, 60)
        XCTAssertEqual(slow.deviceInterval, 900)
        XCTAssertNil(s.latitude)
        XCTAssertNil(s.ratedKW)
    }

    func testEffectiveRatedKW() {
        XCTAssertEqual(SiteSettings.effectiveRatedKW(setting: 7.848, observedMaxKW: 5).kW, 7.848)
        XCTAssertFalse(SiteSettings.effectiveRatedKW(setting: 7.848, observedMaxKW: 5).estimated)
        let est = SiteSettings.effectiveRatedKW(setting: nil, observedMaxKW: 6.21)
        XCTAssertEqual(est.kW, 6.5)
        XCTAssertTrue(est.estimated)
        XCTAssertEqual(SiteSettings.effectiveRatedKW(setting: nil, observedMaxKW: nil).kW, 1)
    }

    func testImportAndFormat() {
        XCTAssertNil(SiteSettings.importedRatedKW(6.0)) // old app default, not a user choice
        XCTAssertNil(SiteSettings.importedRatedKW(0))
        XCTAssertEqual(SiteSettings.importedRatedKW(6.5), 6.5)
        XCTAssertEqual(SiteSettings.formatKW(7.848), "7.848")
        XCTAssertEqual(SiteSettings.formatKW(6.5), "6.5")
        XCTAssertEqual(SiteSettings.formatKW(8), "8")
    }

    func testFromLegacyConfig() {
        let out = SiteSettings.fromLegacyConfig(["host": "pvs.example", "ratedKW": 6.0, "apiPort": 8788.0])
        XCTAssertEqual(out[SiteSettings.Key.host] ?? nil, "pvs.example")
        XCTAssertNil(out[SiteSettings.Key.ratedKW] ?? nil)
        XCTAssertEqual(out[SiteSettings.Key.apiPort] ?? nil, "8788")
    }
}
