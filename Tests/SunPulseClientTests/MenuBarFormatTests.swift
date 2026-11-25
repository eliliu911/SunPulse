import XCTest
import SunPulseKit
@testable import SunPulseClient

final class MenuBarFormatTests: XCTestCase {
    let day = MenuBarInput(pvKW: 3.4249, loadKW: 1.2, gridKW: -2.1, todayPVKWh: 18.63, selfSufficiency: 0.664)

    func text(_ input: MenuBarInput, _ o: MenuBarOptions) -> String {
        MenuBarFormat.content(input, o).plain(icon: o.icon)
    }

    func testPresets() {
        XCTAssertEqual(text(day, .init(preset: .iconOnly)), "☀")
        XCTAssertEqual(text(day, .init(preset: .solar)), "☀ 3.42 kW")
        XCTAssertEqual(text(day, .init(preset: .solarHome)), "☀ 3.42 · ⌂ 1.20 kW")
        XCTAssertEqual(text(day, .init(preset: .grid)), "☀ ↑ 2.10 kW")
        XCTAssertEqual(text(day, .init(preset: .todaySolar, decimals: 1)), "☀ 18.6 kWh")
        XCTAssertEqual(text(day, .init(preset: .selfSufficiency)), "☀ 66%")
        XCTAssertEqual(text(day, .init(preset: .compact, decimals: 1)), "3.4↑2.1")
        XCTAssertEqual(text(day, .init(preset: .solarToday)), "☀ 3.42 kW · 18.6 kWh")
        var noToday = day; noToday.todayPVKWh = nil
        XCTAssertEqual(text(noToday, .init(preset: .solarToday)), "☀ 3.42 kW")
    }

    func testAlertDot() {
        var input = day; input.openAlerts = 2
        XCTAssertFalse(MenuBarFormat.content(input, .init(preset: .solar)).alert) // only the alert centre's level counts
        input.alert = .warning
        XCTAssertEqual(MenuBarFormat.content(input, .init(preset: .solar)).alertLevel, .warning)
        input.serviceRunning = false; input.alert = .critical(acknowledged: false)
        XCTAssertEqual(MenuBarFormat.content(input, .init(preset: .solar)).alertLevel, .critical(acknowledged: false))
        XCTAssertTrue(MenuBarFormat.content(input, .init(preset: .iconOnly)).alert) // also icon-only, and while stopped
        XCTAssertFalse(MenuBarFormat.content(day, .init(preset: .solar)).alert)
    }

    func testShowDataOffIsIconOnly() {
        for p in MenuBarPreset.allCases {
            XCTAssertEqual(MenuBarFormat.content(day, .init(preset: p, showData: false)).pieces, [.icon], "\(p)")
        }
    }

    func testGridArrows() {
        var importing = day; importing.gridKW = 1.6
        XCTAssertEqual(text(importing, .init(preset: .grid, icon: .none)), "↓ 1.60 kW")
        XCTAssertEqual(text(day, .init(preset: .grid, icon: .none)), "↑ 2.10 kW")
        var balanced = day; balanced.gridKW = 0.001
        XCTAssertEqual(text(balanced, .init(preset: .grid, icon: .none)), "0.00 kW")
        XCTAssertEqual(text(importing, .init(preset: .compact, decimals: 1)), "3.4↓1.6")
        XCTAssertEqual(MenuBarFormat.content(importing, .init(preset: .grid)).pieces.last, .text("↓ 1.60 kW", .importing))
        XCTAssertEqual(MenuBarFormat.content(day, .init(preset: .grid)).pieces.last, .text("↑ 2.10 kW", .exporting))
    }

    func testPrecisionAndUnits() {
        XCTAssertEqual(text(day, .init(preset: .solar, decimals: 0)), "☀ 3 kW")
        XCTAssertEqual(text(day, .init(preset: .solar, decimals: 1)), "☀ 3.4 kW")
        XCTAssertEqual(text(day, .init(preset: .solar, decimals: 2, showUnit: false)), "☀ 3.42")
        XCTAssertEqual(text(day, .init(preset: .selfSufficiency, showUnit: false)), "☀ 66")
        XCTAssertEqual(text(day, .init(preset: .solar, icon: .bolt)), "⚡︎ 3.42 kW")
        XCTAssertEqual(text(day, .init(preset: .solar, icon: .none)), "3.42 kW")
        XCTAssertEqual(MenuBarFormat.number(2.005, 9), "2.00") // clamped to 2 decimals, '.' separator
    }

    func testNightShowsIconOnlyWhenEnabled() {
        let night = MenuBarInput(pvKW: 0.001, loadKW: 0.9, gridKW: 0.9, todayPVKWh: 18.6, selfSufficiency: 0.6)
        for preset in MenuBarPreset.allCases {
            XCTAssertEqual(text(night, .init(preset: preset)), "☀", "\(preset)")
        }
        XCTAssertEqual(text(night, .init(preset: .grid, nightIconOnly: false)), "☀ ↓ 0.90 kW")
        XCTAssertEqual(text(night, .init(preset: .todaySolar, decimals: 1, nightIconOnly: false)), "☀ 18.6 kWh")
    }

    func testNightRule() {
        // The 20:58 case: 0.01 kW residual is night (below 0.05 kW).
        let residual = MenuBarInput(pvKW: 0.0118, loadKW: 0.9, gridKW: 0.9)
        XCTAssertTrue(MenuBarFormat.isNight(residual))
        XCTAssertEqual(text(residual, .init(preset: .solar)), "☀")
        // 1 % of the rating when that is higher: 0.08 kW on a 10 kW system is night.
        XCTAssertTrue(MenuBarFormat.isNight(MenuBarInput(pvKW: 0.08, ratedKW: 10)))
        XCTAssertFalse(MenuBarFormat.isNight(MenuBarInput(pvKW: 0.08, ratedKW: 6)))
        // Sun down at the configured location wins over power; unknown location → power only.
        XCTAssertTrue(MenuBarFormat.isNight(MenuBarInput(pvKW: 2, phase: .night)))
        XCTAssertFalse(MenuBarFormat.isNight(MenuBarInput(pvKW: 2, phase: nil)))
        XCTAssertTrue(MenuBarFormat.isNight(MenuBarInput(pvKW: 0.01, phase: .day)))
        // Icon: moon at night; the location's twilight phase wins over power.
        XCTAssertEqual(MenuBarFormat.content(residual, .init(preset: .solar)).phase, .night)
        XCTAssertEqual(MenuBarFormat.content(MenuBarInput(pvKW: 0.01, phase: .sunrise), .init()).phase, .sunrise)
        XCTAssertEqual(MenuBarFormat.content(MenuBarInput(pvKW: 2), .init()).phase, .day)
    }

    func testServiceStoppedIsDimmedIconOnly() {
        var stopped = day; stopped.serviceRunning = false
        let c = MenuBarFormat.content(stopped, .init(preset: .solarHome))
        XCTAssertTrue(c.dimmed)
        XCTAssertEqual(c.pieces, [.icon])
        XCTAssertFalse(MenuBarFormat.content(day, .init()).dimmed)
        XCTAssertEqual(text(MenuBarInput(), .init(preset: .solar, nightIconOnly: false)), "☀") // no data yet
    }
}
