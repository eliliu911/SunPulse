import XCTest
@testable import SunPulseKit

final class PanelSilenceTests: XCTestCase {
    let code = "panel.silent"
    let now = Date(timeIntervalSince1970: 1_000_000)
    var lastEvening: Date { now.addingTimeInterval(-15 * 3600) }
    var sunrise: Date { now.addingTimeInterval(-40 * 60) }

    func panels(_ n: Int, silent: Int, offline: Bool = true) -> [PanelSilence.Panel] {
        (0..<n).map { i in
            i < silent
                ? .init(serial: "s\(i)", label: "P\(i)", lastReport: lastEvening, offline: offline, stale: true)
                : .init(serial: "s\(i)", label: "P\(i)", lastReport: now.addingTimeInterval(-60), offline: false, stale: false)
        }
    }

    func testManySilentTogetherIsOneSiteAlert() {
        // 23 of 24 panels missing in the morning (12-04): one alert, minutes counted from sunrise output.
        let c = PanelSilence.conditions(code: code, panels: panels(24, silent: 23), daytimeSince: sunrise, held: [], now: now)
        XCTAssertEqual(Array(c.keys), [AlertKey(code)])
        XCTAssertEqual(c[AlertKey(code)]?.params, ["count": "23", "total": "24", "minutes": "40"])
        XCTAssertEqual(c[AlertKey(code)]?.since, sunrise)
    }

    func testFewSilentArePerPanel() {
        let c = PanelSilence.conditions(code: code, panels: panels(24, silent: 2), daytimeSince: sunrise, held: [], now: now)
        XCTAssertEqual(Set(c.keys), [AlertKey(code, "s0"), AlertKey(code, "s1")])
        XCTAssertEqual(c[AlertKey(code, "s0")]?.params, ["panel": "P0", "minutes": "40"])
    }

    func testMidDaySilenceCountsFromLastReport() {
        var p = panels(24, silent: 0)
        p[5] = .init(serial: "s5", label: "P5", lastReport: now.addingTimeInterval(-35 * 60), offline: true, stale: true)
        let c = PanelSilence.conditions(code: code, panels: p, daytimeSince: now.addingTimeInterval(-5 * 3600), held: [], now: now)
        XCTAssertEqual(c[AlertKey(code, "s5")]?.params["minutes"], "35")
    }

    func testStaysSilentThroughAnOutputDipUntilItReports() {
        // Site output dipped: state is sleeping, not offline, but nothing has been reported.
        let dip = panels(24, silent: 23, offline: false)
        XCTAssertTrue(PanelSilence.conditions(code: code, panels: dip, daytimeSince: sunrise, held: [], now: now).isEmpty)
        let kept = PanelSilence.conditions(code: code, panels: dip, daytimeSince: sunrise, held: [AlertKey(code)], now: now)
        XCTAssertEqual(kept[AlertKey(code)]?.params["count"], "23")
        let one = panels(24, silent: 1, offline: false)
        XCTAssertEqual(Array(PanelSilence.conditions(code: code, panels: one, daytimeSince: sunrise,
                                                     held: [AlertKey(code, "s0")], now: now).keys), [AlertKey(code, "s0")])
        // Reported again: gone.
        XCTAssertTrue(PanelSilence.conditions(code: code, panels: panels(24, silent: 0), daytimeSince: sunrise,
                                              held: [AlertKey(code)], now: now).isEmpty)
    }

    func testSmallSitesNeedThreeForAGroup() {
        XCTAssertEqual(Set(PanelSilence.conditions(code: code, panels: panels(4, silent: 2), daytimeSince: sunrise, held: [], now: now).keys),
                       [AlertKey(code, "s0"), AlertKey(code, "s1")])
        XCTAssertEqual(Array(PanelSilence.conditions(code: code, panels: panels(4, silent: 3), daytimeSince: sunrise, held: [], now: now).keys),
                       [AlertKey(code)])
    }

    func testSiteMessageIsLocalized() {
        let a = AlertEvent(code: .panelSilent, level: .warning, params: ["count": "23", "total": "24", "minutes": "40"])
        XCTAssertEqual(a.message(locale: Locale(identifier: "zh-Hans")), "24 块面板中 23 块已 40 分钟没有报文（网关数据缺口）")
        XCTAssertEqual(a.message(locale: Locale(identifier: "en")), "23 of 24 panels have not reported for 40 min (gateway data gap)")
    }
}
