import XCTest
@testable import SunPulseKit

final class PanelSilenceTests: XCTestCase {
    let code = "panel.silent"
    let now = Date(timeIntervalSince1970: 1_000_000)
    var lastEvening: Date { now.addingTimeInterval(-15 * 3600) }
    var midnight: Date { now.addingTimeInterval(-8 * 3600) }
    var sunrise: Date { now.addingTimeInterval(-40 * 60) }
    var site: AlertKey { AlertKey(code) }
    func one(_ i: Int) -> AlertKey { AlertKey(code, "s\(i)") }
    func ago(_ minutes: Double) -> Date { now.addingTimeInterval(-minutes * 60) }

    /// `n` panels; `silent`: minutes since the last report by index, the others reported a minute ago.
    func panels(_ n: Int, silent: [Int: Double], offline: Bool = true) -> [PanelSilence.Panel] {
        (0..<n).map { i in
            .init(serial: "s\(i)", label: "P\(i)", lastReport: ago(silent[i] ?? 1), offline: offline && (silent[i] ?? 0) >= 30)
        }
    }
    func same(_ range: Range<Int>, _ minutes: Double) -> [Int: Double] {
        Dictionary(uniqueKeysWithValues: range.map { ($0, minutes) })
    }
    let evening = 15.0 * 60

    func judge(_ panels: [PanelSilence.Panel], daytimeSince: Date?, held: [AlertKey: Date] = [:],
               open: Set<AlertKey> = [], window: TimeInterval = 1800) -> [AlertKey: AlertEngine.Condition] {
        PanelSilence.conditions(code: code, panels: panels, dayStart: midnight, daytimeSince: daytimeSince, held: held,
                                open: open, silentAfter: window, now: now)
    }

    func testManySilentTogetherIsOneSiteAlert() {
        // 23 of 24 panels missing in the morning (12-04): one alert, minutes counted from sunrise output.
        let c = judge(panels(24, silent: same(0..<23, evening)), daytimeSince: sunrise)
        XCTAssertEqual(Array(c.keys), [site])
        XCTAssertEqual(c[site]?.params, ["count": "23", "total": "24", "minutes": "40"])
        XCTAssertEqual(c[site]?.since, sunrise)
    }

    /// 12-14: 5 of 24 panels lost at one moment in the afternoon; 12-09: 10 of 24.
    func testFewerThanHalfSilentTogetherIsOneAlertWithTheirNames() {
        let c = judge(panels(24, silent: same(0..<5, 35)), daytimeSince: ago(300))
        XCTAssertEqual(Array(c.keys), [site])
        XCTAssertEqual(c[site]?.params, ["count": "5", "total": "24", "minutes": "35", "panels": "P0 P1 P2 P3 P4"])
        XCTAssertEqual(c[site]?.since, ago(35))
        XCTAssertEqual(Array(judge(panels(24, silent: same(0..<10, 35)), daytimeSince: ago(300)).keys), [site])
    }

    func testFewSilentArePerPanel() {
        let c = judge(panels(24, silent: same(0..<2, evening)), daytimeSince: sunrise)
        XCTAssertEqual(Set(c.keys), [one(0), one(1)])
        XCTAssertEqual(c[one(0)]?.params, ["panel": "P0", "minutes": "40"])
    }

    /// Panels that failed one by one are faults of their own, each with its alert.
    func testSilentAtDifferentTimesArePerPanel() {
        XCTAssertEqual(Set(judge(panels(24, silent: [3: 35, 7: 70, 9: 120]), daytimeSince: ago(300)).keys), [one(3), one(7), one(9)])
        // Dead for different numbers of days: not one gap either, though all count from this morning.
        let dead = judge(panels(24, silent: [3: evening, 7: evening + 1440, 9: evening + 2880]), daytimeSince: sunrise)
        XCTAssertEqual(Set(dead.keys), [one(3), one(7), one(9)])
        // An older fault keeps its own alert next to a gap.
        var mixed = same(0..<5, 35); mixed[20] = 200
        let c = judge(panels(24, silent: mixed), daytimeSince: ago(300), held: [one(20): ago(200)])
        XCTAssertEqual(Set(c.keys), [site, one(20)])
        XCTAssertEqual(c[site]?.params["count"], "5")
        XCTAssertEqual(c[one(20)]?.params["minutes"], "200")
        // Half of the panels, whenever they went silent, are one alert.
        let half = Dictionary(uniqueKeysWithValues: (0..<12).map { ($0, 35 + Double($0) * 20) })
        XCTAssertEqual(Array(judge(panels(24, silent: half), daytimeSince: ago(400)).keys), [site])
    }

    /// Last reports some minutes apart: the first one to pass the window does not get its own alert.
    func testPanelsAboutToBeSilentCount() {
        let c = judge(panels(24, silent: [0: 31, 1: 29, 2: 26, 3: 24]), daytimeSince: ago(300))
        XCTAssertEqual(Array(c.keys), [site])
        XCTAssertEqual(c[site]?.params["count"], "4")
        // With a short window, panels that report normally never count.
        let short = judge([.init(serial: "s0", label: "P0", lastReport: ago(10), offline: true)] + panels(24, silent: [:]).dropFirst(),
                          daytimeSince: ago(300), window: 600)
        XCTAssertEqual(Array(short.keys), [one(0)])
    }

    /// The site alert keeps its panels until each reports; the last ones do not raise single alerts.
    func testRecoveryInStepsStaysOneAlert() {
        let held = [site: ago(90)]
        let c = judge(panels(24, silent: [1: 90, 4: 88]), daytimeSince: ago(300), held: held)
        XCTAssertEqual(Array(c.keys), [site])
        XCTAssertEqual(c[site]?.params, ["count": "2", "total": "24", "minutes": "90", "panels": "P1 P4"])
        // Another panel failing later is a fault of its own.
        XCTAssertEqual(Set(judge(panels(24, silent: [1: 90, 4: 90, 9: 40]), daytimeSince: ago(300), held: held).keys), [site, one(9)])
        XCTAssertTrue(judge(panels(24, silent: [:]), daytimeSince: ago(300), held: held).isEmpty)
    }

    /// A panel that died yesterday afternoon keeps its alert when the others are missing this morning:
    /// taking it into the site alert would end its own ("mute until it recovers") and notify again.
    func testOpenAlertIsNotTakenOverByAGap() {
        var silent = same(0..<24, evening); silent[7] = evening + 180
        let began = ago(evening + 180)
        let c = judge(panels(24, silent: silent), daytimeSince: sunrise, held: [one(7): began], open: [one(7)])
        XCTAssertEqual(Set(c.keys), [site, one(7)])
        XCTAssertEqual(c[site]?.params["count"], "23")
        XCTAssertEqual(c[one(7)]?.since, began)
        // Not reported on yet: part of the gap, as before.
        XCTAssertEqual(Array(judge(panels(24, silent: silent), daytimeSince: sunrise, held: [one(7): began]).keys), [site])
    }

    /// Five panels dead since yesterday noon; early this morning the healthy ones have yet to report.
    func testOldGroupAlertDoesNotCountPanelsStillAsleep() {
        var silent = same(0..<24, evening)
        for i in 0..<5 { silent[i] = evening + 270 }
        let c = judge(panels(24, silent: silent, offline: false), daytimeSince: nil, held: [site: ago(evening + 270)], open: [site])
        XCTAssertEqual(c[site]?.params["count"], "5")
        XCTAssertEqual(c[site]?.params["panels"], "P0 P1 P2 P3 P4")
    }

    func testRecoveredOnlyOnceReportedAgain() {
        let open = [one(3): ago(300), site: ago(200)]
        func back(_ silent: [Int: Double]) -> Set<AlertKey> {
            PanelSilence.recovered(code: code, panels: panels(24, silent: silent), open: open, silentAfter: 1800)
        }
        // Evening: everyone is quiet by now. P3 and the group's P5 were not heard again; the rest were.
        let asleep = same(0..<24, 100)
        XCTAssertEqual(back(asleep.merging([3: 300, 5: 200]) { $1 }), [])
        XCTAssertEqual(back(asleep.merging([5: 200]) { $1 }), [one(3)])
        XCTAssertEqual(back(asleep), [one(3), site])
    }

    func testMidDaySilenceCountsFromLastReport() {
        XCTAssertEqual(judge(panels(24, silent: [5: 35]), daytimeSince: ago(300))[one(5)]?.params["minutes"], "35")
        // Production began anew after a dip of the site's output: the silence did not.
        XCTAssertEqual(judge(panels(24, silent: [5: 90]), daytimeSince: ago(31))[one(5)]?.params["minutes"], "90")
    }

    func testStaysSilentThroughAnOutputDipUntilItReports() {
        // Site output dipped: state is sleeping, not offline, and there is no current production.
        let dip = panels(24, silent: same(0..<23, evening), offline: false)
        XCTAssertTrue(judge(dip, daytimeSince: nil).isEmpty)
        let kept = judge(dip, daytimeSince: nil, held: [site: sunrise])
        XCTAssertEqual(kept[site]?.params, ["count": "23", "total": "24", "minutes": "40"]) // not 900
        let single = judge(panels(24, silent: [0: evening], offline: false), daytimeSince: nil, held: [one(0): sunrise])
        XCTAssertEqual(single[one(0)]?.params, ["panel": "P0", "minutes": "40"])
        // Reported again: gone.
        XCTAssertTrue(judge(panels(24, silent: [:]), daytimeSince: sunrise, held: [site: sunrise]).isEmpty)
    }

    func testSmallSitesNeedThreeForAGroup() {
        XCTAssertEqual(Set(judge(panels(4, silent: same(0..<2, evening)), daytimeSince: sunrise).keys), [one(0), one(1)])
        XCTAssertEqual(Array(judge(panels(4, silent: same(0..<3, evening)), daytimeSince: sunrise).keys), [site])
    }

    func testSiteMessageIsLocalized() {
        let a = AlertEvent(code: .panelSilent, level: .warning, params: ["count": "23", "total": "24", "minutes": "40"])
        XCTAssertEqual(a.message(locale: Locale(identifier: "zh-Hans")), "24 块面板中 23 块已 40 分钟没有报文（网关数据缺口）")
        XCTAssertEqual(a.message(locale: Locale(identifier: "en")), "23 of 24 panels have not reported for 40 min (gateway data gap)")
        let b = AlertEvent(code: .panelSilent, level: .warning, params: ["count": "3", "total": "24", "minutes": "35", "panels": "P01 P03 P07"])
        XCTAssertEqual(b.message(locale: Locale(identifier: "zh-Hans")), "24 块面板中 3 块已 35 分钟没有报文（可能是网关数据缺口）：P01 P03 P07")
        XCTAssertEqual(b.message(locale: Locale(identifier: "en")), "3 of 24 panels have not reported for 35 min (possibly a gateway data gap): P01 P03 P07")
    }
}
