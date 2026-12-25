import XCTest
@testable import SunPulseKit

final class AlertEngineTests: XCTestCase {
    let t0 = Date(timeIntervalSince1970: 1_795_400_000)
    let low = "panel.low_output"
    let key = AlertKey("panel.low_output", "E1")

    func lowEval(_ on: Bool, judged: Bool = true) -> AlertEngine.Evaluation {
        AlertEngine.Evaluation(code: low, stages: [.init(after: 1800, level: .warning)], judged: judged,
                               conditions: on ? [key: .init(params: ["panel": "P01"])] : [:], dependsOnGateway: true)
    }

    /// Applies actions to an in-memory list, like the database does.
    struct Store {
        var rows: [AlertEngine.Open] = []
        var resolved: [Int64: Date] = [:]
        var next: Int64 = 1
        mutating func apply(_ actions: [AlertEngine.Action]) {
            var newParent: Int64?
            for a in actions {
                switch a {
                case let .open(key, level, status, params, startedAt, requested):
                    let parentID = requested == AlertEngine.newParent ? newParent : requested
                    rows.append(.init(id: next, key: key, level: level, status: status, params: params, startedAt: startedAt, parentID: parentID))
                    if key.code == "gateway.offline" { newParent = next }
                    next += 1
                case let .escalate(id, level, status): mutate(id) { $0.level = level; $0.status = status }
                case let .update(id, params): mutate(id) { $0.params = params }
                case let .startClearing(id, at): mutate(id) { $0.clearingSince = at }
                case let .cancelClearing(id): mutate(id) { $0.clearingSince = nil }
                case let .resolve(id, at): resolved[id] = at; rows.removeAll { $0.id == id }
                case let .attach(id, requested):
                    mutate(id) { $0.parentID = requested == AlertEngine.newParent ? newParent : requested }
                }
            }
        }
        mutating func mutate(_ id: Int64, _ f: (inout AlertEngine.Open) -> Void) {
            if let i = rows.firstIndex(where: { $0.id == id }) { f(&rows[i]) }
        }
    }

    func run(_ e: inout AlertEngine, _ s: inout Store, _ evals: [AlertEngine.Evaluation], at t: Date) {
        s.apply(e.evaluate(evals, open: s.rows, now: t))
    }

    func testConditionMustHoldForTheDuration() {
        var e = AlertEngine(), s = Store()
        for m in stride(from: 0, through: 29, by: 1) { run(&e, &s, [lowEval(true)], at: t0.addingTimeInterval(Double(m) * 60)) }
        XCTAssertTrue(s.rows.isEmpty)
        run(&e, &s, [lowEval(true)], at: t0.addingTimeInterval(30 * 60))
        XCTAssertEqual(s.rows.count, 1)
        XCTAssertEqual(s.rows[0].startedAt, t0) // dated from when the condition began
        XCTAssertEqual(s.rows[0].status, .active)
        // An interruption restarts the clock.
        var e2 = AlertEngine(), s2 = Store()
        run(&e2, &s2, [lowEval(true)], at: t0)
        run(&e2, &s2, [lowEval(false)], at: t0.addingTimeInterval(20 * 60))
        run(&e2, &s2, [lowEval(true)], at: t0.addingTimeInterval(21 * 60))
        run(&e2, &s2, [lowEval(true)], at: t0.addingTimeInterval(40 * 60))
        XCTAssertTrue(s2.rows.isEmpty)
        run(&e2, &s2, [lowEval(true)], at: t0.addingTimeInterval(51 * 60))
        XCTAssertEqual(s2.rows.count, 1)
    }

    func testRecoveryDebounce() {
        var e = AlertEngine(), s = Store()
        run(&e, &s, [lowEval(true)], at: t0)
        run(&e, &s, [lowEval(true)], at: t0.addingTimeInterval(1800))
        XCTAssertEqual(s.rows.count, 1)
        let back = t0.addingTimeInterval(1900)
        run(&e, &s, [lowEval(false)], at: back)
        XCTAssertEqual(s.rows.first?.clearingSince, back)
        // Flaps back within 5 minutes: same alert, debounce cancelled.
        run(&e, &s, [lowEval(true)], at: back.addingTimeInterval(120))
        XCTAssertNil(s.rows.first?.clearingSince)
        let back2 = back.addingTimeInterval(180)
        run(&e, &s, [lowEval(false)], at: back2)
        run(&e, &s, [lowEval(false)], at: back2.addingTimeInterval(299))
        XCTAssertEqual(s.rows.count, 1)
        run(&e, &s, [lowEval(false)], at: back2.addingTimeInterval(300))
        XCTAssertTrue(s.rows.isEmpty)
        XCTAssertEqual(s.resolved[1], back2) // resolved at the moment it recovered
        XCTAssertEqual(s.next, 2)            // never a second alert
    }

    /// service.stopped / gateway.offline: proof of recovery (API answers, real data) resolves the
    /// alert in the same evaluation, dated then, with no debounce; a later failure is a new alert.
    func testResolvesAtOnceSkipsDebounce() {
        var e = AlertEngine(), s = Store()
        func ev(_ on: Bool) -> AlertEngine.Evaluation {
            var x = lowEval(on); x.resolvesAtOnce = true; return x
        }
        run(&e, &s, [ev(true)], at: t0)
        run(&e, &s, [ev(true)], at: t0.addingTimeInterval(1800))
        XCTAssertEqual(s.rows.count, 1)
        let back = t0.addingTimeInterval(1900)
        run(&e, &s, [ev(false)], at: back)
        XCTAssertTrue(s.rows.isEmpty)
        XCTAssertEqual(s.resolved[1], back)
        // Down again: a new alert, counted from its own start.
        let again = back.addingTimeInterval(600)
        run(&e, &s, [ev(true)], at: again)
        run(&e, &s, [ev(true)], at: again.addingTimeInterval(1800))
        XCTAssertEqual(s.rows.count, 1)
        XCTAssertEqual(s.next, 3)
    }

    func testOfflinePendingThenCritical() {
        let code = "gateway.offline", k = AlertKey(code)
        let stages: [AlertEngine.Stage] = [.init(after: 300, level: .warning, status: .pending), .init(after: 900, level: .critical)]
        func eval(_ since: Date?) -> AlertEngine.Evaluation {
            AlertEngine.Evaluation(code: code, stages: stages, conditions: since.map { [k: .init(params: [:], since: $0)] } ?? [:])
        }
        var e = AlertEngine(), s = Store()
        run(&e, &s, [eval(t0)], at: t0.addingTimeInterval(240))
        XCTAssertTrue(s.rows.isEmpty)
        run(&e, &s, [eval(t0)], at: t0.addingTimeInterval(300))
        XCTAssertEqual(s.rows.first?.status, .pending)
        XCTAssertEqual(s.rows.first?.level, .warning)
        run(&e, &s, [eval(t0)], at: t0.addingTimeInterval(960))
        XCTAssertEqual(s.rows.first?.status, .active)
        XCTAssertEqual(s.rows.first?.level, .critical)
        XCTAssertEqual(s.next, 2)
        // A pending stage that clears is gone at once (it never became an alert).
        var e2 = AlertEngine(), s2 = Store()
        run(&e2, &s2, [eval(t0)], at: t0.addingTimeInterval(400))
        run(&e2, &s2, [eval(nil)], at: t0.addingTimeInterval(460))
        XCTAssertTrue(s2.rows.isEmpty)
        XCTAssertEqual(s2.resolved[1], t0.addingTimeInterval(460))
    }

    func testDependentAlertsHangUnderGatewayOffline() {
        let k = AlertKey("gateway.offline")
        let offline = AlertEngine.Evaluation(code: k.code, stages: [.init(after: 900, level: .critical)],
                                             conditions: [k: .init(since: t0)])
        var silent = AlertEngine.Evaluation(code: "panel.silent", stages: [.init(after: 0, level: .warning)], dependsOnGateway: true)
        silent.conditions[AlertKey("panel.silent", "E2")] = .init(params: ["panel": "P02"])
        var e = AlertEngine(), s = Store()
        // Low output already open before the outage: a fault of its own, it stays on its own.
        run(&e, &s, [lowEval(true)], at: t0.addingTimeInterval(-3600))
        run(&e, &s, [lowEval(true)], at: t0.addingTimeInterval(-1700))
        XCTAssertEqual(s.rows.map(\.key.code), [low])
        run(&e, &s, [offline, silent, lowEval(true)], at: t0.addingTimeInterval(1000))
        let parent = s.rows.first { $0.key.code == "gateway.offline" }!
        XCTAssertEqual(s.rows.first { $0.key.code == "panel.silent" }?.parentID, parent.id)
        XCTAssertNil(s.rows.first { $0.key.code == low }?.parentID)
        // Not dependent rules never get a parent.
        let reboot = AlertEngine.Evaluation(code: "gateway.reboots", stages: [.init(after: 0, level: .info)],
                                            conditions: [AlertKey("gateway.reboots"): .init()])
        run(&e, &s, [offline, silent, lowEval(true), reboot], at: t0.addingTimeInterval(1100))
        XCTAssertNil(s.rows.first { $0.key.code == "gateway.reboots" }?.parentID)
    }

    /// 0.11.32: not being able to judge is not recovery. A broken panel used to "recover" every
    /// evening and be raised again every morning, so "mute until it recovers" lasted a day.
    func testUnjudgedKeepsTheAlertOpen() {
        var e = AlertEngine(), s = Store()
        run(&e, &s, [lowEval(true)], at: t0)
        run(&e, &s, [lowEval(true)], at: t0.addingTimeInterval(1800))
        // Night, next morning (same alert, same beginning), then clouds.
        for h in 1..<20 { run(&e, &s, [lowEval(false, judged: false)], at: t0.addingTimeInterval(Double(h) * 3600)) }
        run(&e, &s, [lowEval(true)], at: t0.addingTimeInterval(20 * 3600))
        run(&e, &s, [lowEval(false, judged: false)], at: t0.addingTimeInterval(21 * 3600))
        XCTAssertEqual(s.rows.map(\.id), [1])
        XCTAssertEqual(s.rows[0].startedAt, t0)
        XCTAssertNil(s.rows[0].clearingSince)
        // Recovery that could not be confirmed before it got dark starts over.
        run(&e, &s, [lowEval(false)], at: t0.addingTimeInterval(22 * 3600))
        XCTAssertNotNil(s.rows[0].clearingSince)
        run(&e, &s, [lowEval(false, judged: false)], at: t0.addingTimeInterval(22 * 3600 + 60))
        XCTAssertNil(s.rows[0].clearingSince)
        // Judged and fine: that is recovery.
        let fine = t0.addingTimeInterval(44 * 3600)
        run(&e, &s, [lowEval(false)], at: fine)
        run(&e, &s, [lowEval(false)], at: fine.addingTimeInterval(300))
        XCTAssertEqual(s.resolved[1], fine)
        // Nothing opens while the rule is not judged.
        for m in 0..<90 { run(&e, &s, [lowEval(true, judged: false)], at: fine.addingTimeInterval(Double(600 + m * 60))) }
        XCTAssertTrue(s.rows.isEmpty)
    }

    func testUnknownSubjectStaysAndProofCountsAtNight() {
        var e = AlertEngine(), s = Store()
        run(&e, &s, [lowEval(true)], at: t0)
        run(&e, &s, [lowEval(true)], at: t0.addingTimeInterval(1800))
        var unknown = lowEval(false); unknown.unknown = [key]
        for m in 0..<60 { run(&e, &s, [unknown], at: t0.addingTimeInterval(Double(1860 + m * 60))) }
        XCTAssertEqual(s.rows.map(\.id), [1])
        // Proof of recovery ends it in the dark too, after the usual five minutes.
        var night = lowEval(false, judged: false); night.recovered = [key]
        let back = t0.addingTimeInterval(8 * 3600)
        run(&e, &s, [night], at: back)
        XCTAssertEqual(s.rows.first?.clearingSince, back)
        run(&e, &s, [night], at: back.addingTimeInterval(300))
        XCTAssertEqual(s.resolved[1], back)
    }

    /// An alert that appeared during an outage is quiet under it. When the outage is over it ends if
    /// nothing can be said about it, and stands on its own once it outlives the outage.
    func testAlertFromAnOutageAfterTheOutage() {
        let k = AlertKey("gateway.offline")
        func offline(_ on: Bool) -> AlertEngine.Evaluation {
            .init(code: k.code, stages: [.init(after: 900, level: .critical)], conditions: on ? [k: .init(since: t0)] : [:], resolvesAtOnce: true)
        }
        func at(_ m: Double) -> Date { t0.addingTimeInterval(m * 60) }
        func duringOutage() -> (AlertEngine, Store) {
            var e = AlertEngine(), s = Store()
            for m in stride(from: 0.0, through: 60, by: 10) { run(&e, &s, [offline(true), lowEval(true)], at: at(m)) }
            XCTAssertEqual(s.rows.first { $0.key == key }?.parentID, s.rows.first { $0.key == k }?.id)
            return (e, s)
        }
        // Back at night: explained by the outage.
        var (e, s) = duringOutage()
        run(&e, &s, [offline(false), lowEval(false, judged: false)], at: at(61))
        XCTAssertTrue(s.rows.isEmpty)
        // Back by day and still low: on its own after the rule's 30 minutes, the same alert.
        (e, s) = duringOutage()
        let id = s.rows.first { $0.key == key }!.id
        for m in 61..<91 { run(&e, &s, [offline(false), lowEval(true)], at: at(Double(m))) }
        XCTAssertNotNil(s.rows.first { $0.id == id }?.parentID)
        run(&e, &s, [offline(false), lowEval(true)], at: at(91))
        XCTAssertEqual(s.rows.map(\.id), [id])
        XCTAssertNil(s.rows[0].parentID)
        // A second outage soon after the first takes it over; the wait starts again.
        (e, s) = duringOutage()
        for m in 61..<80 { run(&e, &s, [offline(false), lowEval(true)], at: at(Double(m))) }
        run(&e, &s, [offline(true), lowEval(true)], at: at(80))
        let second = s.rows.first { $0.key == k }!
        XCTAssertEqual(s.rows.first { $0.key == key }?.parentID, second.id)
        for m in 81..<100 { run(&e, &s, [offline(false), lowEval(true)], at: at(Double(m))) }
        XCTAssertNotNil(s.rows.first { $0.key == key }?.parentID)
    }

    func testDurationText() {
        let zh = Locale(identifier: "zh-Hans"), en = Locale(identifier: "en")
        let cases = [(47, "47 分钟", "47 min"), (119, "119 分钟", "119 min"), (120, "2 小时", "2 h"), (312, "5 小时 12 分钟", "5 h 12 min"),
                     (2879, "47 小时 59 分钟", "47 h 59 min"), (2880, "2 天", "2 d"), (4560, "3 天 4 小时", "3 d 4 h")]
        for (m, a, b) in cases {
            XCTAssertEqual(AlertEvent.duration(minutes: m, locale: zh), a)
            XCTAssertEqual(AlertEvent.duration(minutes: m, locale: en), b)
        }
        let p = AlertEvent(code: .panelSilent, level: .warning, params: ["panel": "P11", "minutes": "4560"])
        XCTAssertEqual(p.message(locale: zh), "面板 P11 已 3 天 4 小时没有报文")
        XCTAssertEqual(p.message(locale: en), "Panel P11 has not reported for 3 d 4 h")
        for (code, params) in [(AlertEvent.Code.gatewayOffline, ["minutes": "505"]), (.serviceStopped, ["minutes": "505"]),
                               (.meterStale, ["meter": "production", "minutes": "505"]), (.nightImport, ["kw": "3.2", "minutes": "505"])] {
            let e = AlertEvent(code: code, level: .warning, params: params)
            XCTAssertTrue(e.message(locale: zh).contains("8 小时 25 分钟"), e.message(locale: zh))
            XCTAssertTrue(e.message(locale: en).contains("8 h 25 min"), e.message(locale: en))
        }
    }

    func testRuleFailureMessage() {
        let e = AlertEvent(code: .ruleFailed, level: .warning, params: ["count": "2", "rules": "panel.low_output,panel.hotspot", "minutes": "130"])
        XCTAssertEqual(e.message(locale: Locale(identifier: "zh-Hans")), "有 2 条预警规则运行出错，已持续 2 小时 10 分钟，期间不会发出这类预警；其他规则正常")
        XCTAssertEqual(e.message(locale: Locale(identifier: "en")),
                       "Alert rules not working: 2, for 2 h 10 min. They raise no alerts meanwhile; all other rules work")
    }

    func testSwitchedOffResolvesAtOnce() {
        var e = AlertEngine(), s = Store()
        run(&e, &s, [lowEval(true)], at: t0)
        run(&e, &s, [lowEval(true)], at: t0.addingTimeInterval(1800))
        XCTAssertEqual(s.rows.count, 1)
        var off1 = lowEval(true, judged: false); off1.stages = []
        run(&e, &s, [off1], at: t0.addingTimeInterval(1860))
        XCTAssertTrue(s.rows.isEmpty)
        // Switched off: nothing opens however long it holds.
        var off = lowEval(true); off.stages = []
        var e2 = AlertEngine(), s2 = Store()
        for m in 0..<90 { run(&e2, &s2, [off], at: t0.addingTimeInterval(Double(m) * 60)) }
        XCTAssertTrue(s2.rows.isEmpty)
    }

    func testDaytimeWindowIsSunriseToSunsetMinusAnHour() throws {
        let tz = TimeZone(identifier: "America/Los_Angeles")!
        let day = SolarClock.day(for: t0, latitude: 34.05, longitude: -118.24, timeZone: tz)
        let w = try XCTUnwrap(AlertDaytime.window(on: t0, latitude: 34.05, longitude: -118.24, timeZone: tz))
        XCTAssertEqual(w.lowerBound, day.sunrise!.addingTimeInterval(3600))
        XCTAssertEqual(w.upperBound, day.sunset!.addingTimeInterval(-3600))
        XCTAssertFalse(AlertDaytime.contains(day.sunrise!.addingTimeInterval(1800), latitude: 34.05, longitude: -118.24, timeZone: tz))
        XCTAssertTrue(AlertDaytime.contains(day.solarNoon, latitude: 34.05, longitude: -118.24, timeZone: tz))
        XCTAssertFalse(AlertDaytime.contains(day.sunset!.addingTimeInterval(-1800), latitude: 34.05, longitude: -118.24, timeZone: tz))
    }

    func testRuleConfigDefaultsStorageAndClamping() {
        var s = SiteSettings()
        XCTAssertEqual(s.alertRule(.gatewayOffline), AlertRuleConfig(on: true, min: 15))
        XCTAssertEqual(s.alertRule(.gatewayOfflinePending), AlertRuleConfig(on: true, min: 5))
        XCTAssertEqual(s.alertRule(.panelLow), AlertRuleConfig(on: true, min: 30, value: 70))
        XCTAssertEqual(s.alertRule(.nightImport).on, false)
        XCTAssertEqual(s.alertRule(.siteLowMidday).on, false) // not built yet
        XCTAssertEqual(s.panelLowPercent, 30)
        // Older keys seed the panel rules; stored JSON wins; silly values are clamped.
        s.values["panels.lowPercent"] = "40"
        XCTAssertEqual(s.alertRule(.panelLow).value, 60)
        s.values[AlertRuleConfig.key(.panelLow)] = #"{"on":false,"value":75}"#
        XCTAssertEqual(s.alertRule(.panelLow), AlertRuleConfig(on: false, min: 30, value: 75))
        XCTAssertEqual(s.panelLowPercent, 25)
        s.values[AlertRuleConfig.key(.gatewayOffline)] = #"{"min":0}"#
        XCTAssertEqual(s.alertRule(.gatewayOffline).min, 1)
        XCTAssertEqual(SiteSettings.alertRuleJSON(AlertRuleConfig(on: true, min: 15)), #"{"min":15,"on":true}"#)
    }

    func testQuietHoursWrapPastMidnight() {
        let tz = TimeZone(identifier: "UTC")!
        func at(_ h: Int, _ m: Int = 0) -> Date { Date(timeIntervalSince1970: 1_795_392_000 + Double(h * 3600 + m * 60)) } // 00:00 UTC
        var p = AlertNotifyPrefs()
        XCTAssertTrue(p.inQuietHours(at(22), timeZone: tz))
        XCTAssertTrue(p.inQuietHours(at(3), timeZone: tz))
        XCTAssertTrue(p.inQuietHours(at(6, 59), timeZone: tz))
        XCTAssertFalse(p.inQuietHours(at(7), timeZone: tz))
        XCTAssertFalse(p.inQuietHours(at(21, 59), timeZone: tz))
        p.dndStart = 13 * 60; p.dndEnd = 14 * 60
        XCTAssertTrue(p.inQuietHours(at(13, 30), timeZone: tz))
        XCTAssertFalse(p.inQuietHours(at(22), timeZone: tz))
        p.dndOn = false
        XCTAssertFalse(p.inQuietHours(at(13, 30), timeZone: tz))
        XCTAssertEqual(AlertNotifyPrefs.minutes("07:30"), 450)
        XCTAssertNil(AlertNotifyPrefs.minutes("25:00"))
        let s = SiteSettings(["alerts.dnd.start": "23:15", "alerts.dnd.allowCritical": "0"])
        XCTAssertEqual(s.alertNotify.dndStart, 23 * 60 + 15)
        XCTAssertFalse(s.alertNotify.dndAllowCritical)
    }

    func testMuteUntil() {
        let tz = TimeZone(identifier: "America/Los_Angeles")!
        XCTAssertEqual(AlertMute.hour.until(now: t0, timeZone: tz), t0.addingTimeInterval(3600))
        XCTAssertNil(AlertMute.untilRecovery.until(now: t0, timeZone: tz))
        var cal = Calendar(identifier: .gregorian); cal.timeZone = tz
        let end = AlertMute.today.until(now: t0, timeZone: tz)!
        XCTAssertEqual(end, cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: t0)))
    }

    /// 0.11.17: the roof view's hot-spot threshold and the alert rule are one value.
    func testHotspotThresholdHasOneSource() {
        XCTAssertEqual(SiteSettings().hotspotDeltaC, 8)
        // The legacy key seeds the rule…
        let legacy = SiteSettings([SiteSettings.Key.hotspotDeltaC: "12"])
        XCTAssertEqual(legacy.hotspotDeltaC, 12)
        XCTAssertEqual(legacy.alertRule(.panelHotspot).value, 12)
        // …and a stored rule value wins for both.
        let json = SiteSettings.alertRuleJSON(AlertRuleConfig(on: true, value: 15))
        let both = SiteSettings([SiteSettings.Key.hotspotDeltaC: "12", AlertRuleConfig.key(.panelHotspot): json])
        XCTAssertEqual(both.hotspotDeltaC, 15)
        XCTAssertEqual(both.alertRule(.panelHotspot).value, 15)
        // Clamped to the rule's range.
        XCTAssertEqual(SiteSettings([SiteSettings.Key.hotspotDeltaC: "99"]).hotspotDeltaC, 30)
    }
}
