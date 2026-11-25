import XCTest
@testable import SunPulseKit

final class DockPolicyTests: XCTestCase {
    func testModeFollowsOpenWindows() {
        XCTAssertEqual(DockPolicy.mode(enabled: true, menuBarIconShown: true, appWindowsOpen: 0), .accessory)
        XCTAssertEqual(DockPolicy.mode(enabled: true, menuBarIconShown: true, appWindowsOpen: 1), .regular)
        XCTAssertEqual(DockPolicy.mode(enabled: true, menuBarIconShown: true, appWindowsOpen: 2), .regular) // e.g. About too
    }

    func testOffOrNoMenuBarIconKeepsDock() {
        XCTAssertEqual(DockPolicy.mode(enabled: false, menuBarIconShown: true, appWindowsOpen: 0), .regular)
        XCTAssertEqual(DockPolicy.mode(enabled: true, menuBarIconShown: false, appWindowsOpen: 0), .regular)
    }

    func testHelperWindowsDoNotCount() {
        XCTAssertTrue(DockPolicy.countsAsAppWindow(className: "SwiftUI.AppKitWindow", isVisible: true, isMiniaturized: false, level: 0))
        XCTAssertTrue(DockPolicy.countsAsAppWindow(className: "NSPanel", isVisible: true, isMiniaturized: false, level: 0)) // About
        XCTAssertTrue(DockPolicy.countsAsAppWindow(className: "SwiftUI.AppKitWindow", isVisible: false, isMiniaturized: true, level: 0))
        XCTAssertFalse(DockPolicy.countsAsAppWindow(className: "SwiftUI.AppKitWindow", isVisible: false, isMiniaturized: false, level: 0))
        XCTAssertFalse(DockPolicy.countsAsAppWindow(className: "NSStatusBarWindow", isVisible: true, isMiniaturized: false, level: 25))
        XCTAssertFalse(DockPolicy.countsAsAppWindow(className: "SwiftUI.MenuBarExtraWindow", isVisible: true, isMiniaturized: false, level: 0))
        XCTAssertFalse(DockPolicy.countsAsAppWindow(className: "NSPopupMenuWindow", isVisible: true, isMiniaturized: false, level: 101))
        XCTAssertFalse(DockPolicy.countsAsAppWindow(className: "SomethingElse", isVisible: true, isMiniaturized: false, level: 25))
    }

    func testLaunch() {
        // By hand: always the window.
        XCTAssertTrue(DockPolicy.showWindowAtLaunch(enabled: true, menuBarIconShown: true, launchedAtLogin: false,
                                                    relaunchedAfterUpdate: false, windowWasOpen: false))
        // Login item / update relaunch: as the user left it (unknown → window).
        XCTAssertFalse(DockPolicy.showWindowAtLaunch(enabled: true, menuBarIconShown: true, launchedAtLogin: true,
                                                     relaunchedAfterUpdate: false, windowWasOpen: false))
        XCTAssertTrue(DockPolicy.showWindowAtLaunch(enabled: true, menuBarIconShown: true, launchedAtLogin: true,
                                                    relaunchedAfterUpdate: false, windowWasOpen: true))
        XCTAssertFalse(DockPolicy.showWindowAtLaunch(enabled: true, menuBarIconShown: true, launchedAtLogin: false,
                                                     relaunchedAfterUpdate: true, windowWasOpen: false))
        XCTAssertTrue(DockPolicy.showWindowAtLaunch(enabled: true, menuBarIconShown: true, launchedAtLogin: true,
                                                    relaunchedAfterUpdate: false, windowWasOpen: nil))
        // Setting off or no menu bar icon: old behaviour, always the window.
        XCTAssertTrue(DockPolicy.showWindowAtLaunch(enabled: false, menuBarIconShown: true, launchedAtLogin: true,
                                                    relaunchedAfterUpdate: false, windowWasOpen: false))
        XCTAssertTrue(DockPolicy.showWindowAtLaunch(enabled: true, menuBarIconShown: false, launchedAtLogin: true,
                                                    relaunchedAfterUpdate: false, windowWasOpen: false))
    }

    func testSettingDefaultsOn() {
        XCTAssertTrue(SiteSettings().hideDockWhenClosed)
        XCTAssertFalse(SiteSettings([SiteSettings.Key.hideDockWhenClosed: "0"]).hideDockWhenClosed)
    }
}
