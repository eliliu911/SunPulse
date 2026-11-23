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
