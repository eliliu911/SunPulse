import XCTest
import SunPulseKit
@testable import SunPulseClient

final class AlertNotifierTests: XCTestCase {
    let utc = TimeZone(identifier: "UTC")!
    /// 2026-11-24 12:00 UTC (outside the default 22:00–07:00 quiet hours).
    let noon = Date(timeIntervalSince1970: 1_795_435_200)
    var t: Int64 { Int64(noon.timeIntervalSince1970) }

    func alert(_ id: Int64, _ level: String, status: String = "active", code: String = "gateway.offline", start: Int64? = nil,
               resolved: Int64? = nil, acked: Int64? = nil, parent: Int64? = nil, muted: Int64? = nil, muteKind: String? = nil) -> APIAlert {
        APIAlert(id: id, code: code, level: level, raisedAt: start ?? t - 600, resolvedAt: resolved,
                 status: resolved != nil ? "resolved" : acked != nil ? "acknowledged" : status, startedAt: start ?? t - 960,
                 ackedAt: acked, mutedUntil: muted, muteKind: muteKind, parentID: parent)
    }

    func testCriticalNotifiesOnceThenEvery30MinutesUntilAcknowledged() {
        var s = AlertNotifier.State()
        var p = AlertNotifyPrefs(); p.sound = true
        var notes = AlertNotifier.decide([alert(1, "critical")], prefs: p, now: noon, timeZone: utc, state: &s)
        XCTAssertEqual(notes.map(\.kind), [.new]); XCTAssertEqual(notes.first?.sound, true)
        notes = AlertNotifier.decide([alert(1, "critical")], prefs: p, now: noon.addingTimeInterval(1799), timeZone: utc, state: &s)
        XCTAssertTrue(notes.isEmpty)
        notes = AlertNotifier.decide([alert(1, "critical")], prefs: p, now: noon.addingTimeInterval(1800), timeZone: utc, state: &s)
        XCTAssertEqual(notes.map(\.kind), [.reminder])
        notes = AlertNotifier.decide([alert(1, "critical", acked: t + 1900)], prefs: p, now: noon.addingTimeInterval(3700),
                                     timeZone: utc, state: &s)
        XCTAssertTrue(notes.isEmpty) // acknowledged: no more reminders
        p.repeatCritical = false
        var s2 = AlertNotifier.State()
        _ = AlertNotifier.decide([alert(2, "critical")], prefs: p, now: noon, timeZone: utc, state: &s2)
        XCTAssertTrue(AlertNotifier.decide([alert(2, "critical")], prefs: p, now: noon.addingTimeInterval(4000), timeZone: utc, state: &s2).isEmpty)
    }

    func testRecoveryNotificationWithDuration() {
        var s = AlertNotifier.State()
        let p = AlertNotifyPrefs()
        _ = AlertNotifier.decide([alert(1, "critical", start: t - 960)], prefs: p, now: noon, timeZone: utc, state: &s)
        let notes = AlertNotifier.decide([alert(1, "critical", start: t - 960, resolved: t + 60)], prefs: p,
                                         now: noon.addingTimeInterval(400), timeZone: utc, state: &s)
        XCTAssertEqual(notes, [.init(alertID: 1, kind: .recovered, level: "critical", sound: false, minutes: 17)])
        XCTAssertTrue(AlertNotifier.decide([alert(1, "critical", start: t - 960, resolved: t + 60)], prefs: p,
                                           now: noon.addingTimeInterval(500), timeZone: utc, state: &s).isEmpty)
        // Warnings do not announce recovery.
        var s2 = AlertNotifier.State()
        _ = AlertNotifier.decide([alert(3, "warning")], prefs: p, now: noon, timeZone: utc, state: &s2)
        XCTAssertTrue(AlertNotifier.decide([alert(3, "warning", resolved: t)], prefs: p, now: noon, timeZone: utc, state: &s2).isEmpty)
    }

    func testQuietHours() {
        let night = noon.addingTimeInterval(11 * 3600) // 23:00 UTC
        var p = AlertNotifyPrefs()
        var s = AlertNotifier.State()
        // Warnings are silent and skipped during quiet hours (not delivered later either).
        XCTAssertTrue(AlertNotifier.decide([alert(1, "warning")], prefs: p, now: night, timeZone: utc, state: &s).isEmpty)
        XCTAssertTrue(AlertNotifier.decide([alert(1, "warning")], prefs: p, now: night.addingTimeInterval(9 * 3600), timeZone: utc, state: &s).isEmpty)
        // Critical still pops up by default …
        XCTAssertEqual(AlertNotifier.decide([alert(2, "critical")], prefs: p, now: night, timeZone: utc, state: &s).count, 1)
        // … unless that is switched off.
        p.dndAllowCritical = false
        var s2 = AlertNotifier.State()
        XCTAssertTrue(AlertNotifier.decide([alert(3, "critical")], prefs: p, now: night, timeZone: utc, state: &s2).isEmpty)
        // Outside quiet hours a warning notifies, without sound.
        var s3 = AlertNotifier.State()
        p.sound = true
        let n = AlertNotifier.decide([alert(4, "warning")], prefs: p, now: noon, timeZone: utc, state: &s3)
        XCTAssertEqual(n.map(\.sound), [false])
    }

    func testPendingInfoChildrenMutedAndOffAreNotNotified() {
        let p = AlertNotifyPrefs()
        var s = AlertNotifier.State()
        let list = [alert(1, "warning", status: "pending"),                         // offline 5 min: yellow only
                    alert(2, "info", code: "gateway.reboots"),
                    alert(3, "warning", code: "panel.silent", parent: 9),          // under gateway offline
                    alert(4, "critical", muted: t + 3600, muteKind: "hour"),
                    alert(5, "critical", muteKind: "recovery")]
        XCTAssertTrue(AlertNotifier.decide(list, prefs: p, now: noon, timeZone: utc, state: &s).isEmpty)
        // Mute over: the alert notifies again.
        XCTAssertEqual(AlertNotifier.decide([alert(4, "critical", muted: t + 3600, muteKind: "hour")], prefs: p,
                                            now: noon.addingTimeInterval(3601), timeZone: utc, state: &s).map(\.alertID), [4])
        var off = p; off.system = false
        var s2 = AlertNotifier.State()
        XCTAssertTrue(AlertNotifier.decide([alert(6, "critical")], prefs: off, now: noon, timeZone: utc, state: &s2).isEmpty)
    }

    /// 0.11.33: an update restarts the app and sunpulsed; until sunpulsed answers, the list is empty.
    /// That made the app forget what it had notified, and every open warning popped up again.
    func testRestartDoesNotNotifyAgain() throws {
        let p = AlertNotifyPrefs()
        var s = AlertNotifier.State()
        XCTAssertEqual(AlertNotifier.decide([alert(1, "warning"), alert(2, "critical")], prefs: p, now: noon, timeZone: utc, state: &s).count, 2)
        // Restart: the state as saved, no list yet, then the list.
        s = try JSONDecoder().decode(AlertNotifier.State.self, from: JSONEncoder().encode(s))
        for i in 1...3 {
            XCTAssertTrue(AlertNotifier.decide([], listKnown: false, prefs: p, now: noon.addingTimeInterval(Double(i) * 5), timeZone: utc, state: &s).isEmpty)
        }
        XCTAssertTrue(AlertNotifier.decide([alert(1, "warning"), alert(2, "critical")], prefs: p, now: noon.addingTimeInterval(20),
                                           timeZone: utc, state: &s).isEmpty)
        // New ones still notify, and what is over is forgotten once the list is known.
        XCTAssertEqual(AlertNotifier.decide([alert(3, "warning")], prefs: p, now: noon.addingTimeInterval(30), timeZone: utc, state: &s).map(\.alertID), [3])
        XCTAssertNil(s.records[1])
        XCTAssertNotNil(s.records[2]) // its recovery is still to be announced
    }

    /// An acknowledged alert is not news, even if there is no record of it (e.g. settings were reset).
    func testAcknowledgedAlertIsNotNewsButItsEscalationIs() {
        let p = AlertNotifyPrefs()
        var s = AlertNotifier.State()
        XCTAssertTrue(AlertNotifier.decide([alert(1, "warning", acked: t), alert(2, "critical", acked: t)], prefs: p, now: noon,
                                           timeZone: utc, state: &s).isEmpty)
        let n = AlertNotifier.decide([alert(1, "critical"), alert(2, "critical", acked: t)], prefs: p, now: noon.addingTimeInterval(3600),
                                     timeZone: utc, state: &s)
        XCTAssertEqual(n.map(\.alertID), [1]); XCTAssertEqual(n.map(\.kind), [.new])
    }

    func testEscalationFromPendingNotifiesAsCritical() {
        let p = AlertNotifyPrefs()
        var s = AlertNotifier.State()
        XCTAssertTrue(AlertNotifier.decide([alert(1, "warning", status: "pending")], prefs: p, now: noon, timeZone: utc, state: &s).isEmpty)
        let n = AlertNotifier.decide([alert(1, "critical")], prefs: p, now: noon.addingTimeInterval(600), timeZone: utc, state: &s)
        XCTAssertEqual(n.map(\.kind), [.new]); XCTAssertEqual(n.map(\.level), ["critical"])
    }

    func testMenuBarIndicator() {
        XCTAssertEqual(MenuBarAlert.from([], now: noon), .none)
        XCTAssertEqual(MenuBarAlert.from([alert(1, "info", code: "gateway.reboots")], now: noon), .none)
        XCTAssertEqual(MenuBarAlert.from([alert(1, "warning", status: "pending")], now: noon), .warning)
        XCTAssertEqual(MenuBarAlert.from([alert(1, "warning"), alert(2, "critical")], now: noon), .critical(acknowledged: false))
        XCTAssertEqual(MenuBarAlert.from([alert(2, "critical", acked: t)], now: noon), .critical(acknowledged: true))
        XCTAssertEqual(MenuBarAlert.from([alert(2, "critical", resolved: t)], now: noon), .none)
        XCTAssertEqual(MenuBarAlert.from([alert(2, "critical")], now: noon, enabled: false), .none)
        // Children of the offline alert do not add their own indicator.
        XCTAssertEqual(MenuBarAlert.from([alert(3, "warning", code: "panel.silent", parent: 9)], now: noon), .none)
        // Flashing: red every other second; solid once acknowledged or with Reduce Motion.
        let flashing = MenuBarAlert.critical(acknowledged: false)
        XCTAssertNotEqual(flashing.redVisible(now: noon, reduceMotion: false), flashing.redVisible(now: noon.addingTimeInterval(1), reduceMotion: false))
        XCTAssertTrue(flashing.redVisible(now: noon.addingTimeInterval(1), reduceMotion: true))
        XCTAssertTrue(flashing.redVisible(now: noon, reduceMotion: true))
        XCTAssertTrue(MenuBarAlert.critical(acknowledged: true).redVisible(now: noon.addingTimeInterval(1), reduceMotion: false))
        XCTAssertFalse(MenuBarAlert.warning.redVisible(now: noon, reduceMotion: false))
    }

    func testCSVQuotingAndFormulaGuard() {
        XCTAssertEqual(AlertCSV.csv([["a", "b,c", "say \"hi\""], ["=1+1", "面板"]]),
                       "a,\"b,c\",\"say \"\"hi\"\"\"\r\n'=1+1,面板\r\n")
    }

    func testOlderAlertJSONDecodes() throws {
        let a: [APIAlert] = try SunPulseAPIClient.decode(Data("""
            {"data":[{"id":1,"code":"gateway.offline","level":"critical","params":{},"raisedAt":10,"resolvedAt":20}]}
            """.utf8))
        XCTAssertEqual(a.first?.status, "resolved")
        XCTAssertEqual(a.first?.start, 10)
    }
}
