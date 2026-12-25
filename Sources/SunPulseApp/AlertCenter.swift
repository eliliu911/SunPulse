import AppKit
import Foundation
import Observation
import SunPulseClient
import SunPulseKit
import SunPulseStore
import UserNotifications

/// The app's side of the alert centre: fetches alerts from sunpulsed (which judges the rules and
/// records them), judges `service.stopped` itself (sunpulsed cannot report its own absence), drives
/// the menu bar indicator and posts system notifications. Acknowledge / mute go to sunpulsed.
@MainActor @Observable
final class AlertCenter {
    static let shared = AlertCenter()

    /// Open alerts plus those that changed in the last 24 hours, newest first.
    private(set) var alerts: [APIAlert] = []
    private(set) var lastError: String?

    @ObservationIgnored private var apiAlerts: [APIAlert] = []
    @ObservationIgnored private var localAlerts: [APIAlert] = []
    /// Both lists have been read since the app started.
    @ObservationIgnored private var apiKnown = false
    @ObservationIgnored private var localKnown = false
    @ObservationIgnored private var serviceEngine = AlertEngine()
    @ObservationIgnored private var lastReachable = Date()
    @ObservationIgnored private var notifierState = AlertCenter.loadState()
    @ObservationIgnored private var askedPermission = false
    @ObservationIgnored private var simulation: Simulation?
    @ObservationIgnored private var delegate: NotificationDelegate?

    static let stateKey = "SunPulseAlertNotifierState"

    init() {
        #if DEBUG || SUNPULSE_DEV
        simulation = Simulation.fromArguments()
        #endif
    }

    var prefs: AlertNotifyPrefs { SiteStore.shared.settings.alertNotify }

    var menuBarAlert: MenuBarAlert { MenuBarAlert.from(alerts, now: Date(), enabled: prefs.menuBar) }

    var openAlerts: [APIAlert] { alerts.filter(\.isOpen) }
    /// Top-level open critical alerts (red banner, pinned on the alerts page).
    /// An alert whose condition has stopped (recovery being confirmed) is not shown as a red banner.
    var openCritical: [APIAlert] {
        openAlerts.filter { $0.level == "critical" && !$0.isPending && $0.parentID == nil && $0.clearingSince == nil }
    }

    // MARK: Refresh

    /// Called from the model's fast refresh with the current connection state.
    func refresh(client: SunPulseAPIClient, reachable: Bool) async {
        let now = Date()
        if reachable {
            lastReachable = now
            if let a = try? await client.alerts(since: now.addingTimeInterval(-86_400), limit: 500) {
                apiAlerts = a.filter { $0.code != AlertEvent.Code.serviceStopped.rawValue }
                apiKnown = true
            }
        }
        judgeService(reachable: reachable, now: now)
        merge(now: now)
        notify(now: now)
    }

    /// service.stopped: the app has not reached sunpulsed for the rule's duration (2 min). Written to
    /// the shared database directly — sunpulsed is the one that is down.
    private func judgeService(reachable: Bool, now: Date) {
        guard let db = SiteStore.shared.db else { return }
        let rule = AlertRule.rule(.serviceStopped), cfg = SiteStore.shared.settings.alertRule(.serviceStopped)
        // Reaching the API is proof sunpulsed is back: resolve at once (no 5-minute hold).
        var e = AlertEngine.Evaluation(code: rule.code, stages: cfg.on ? [.init(after: cfg.minutes, level: rule.level)] : [],
                                       resolvesAtOnce: true)
        if !reachable {
            e.conditions[AlertKey(rule.code)] = .init(params: ["minutes": String(Int(now.timeIntervalSince(lastReachable) / 60))],
                                                      since: lastReachable)
        }
        do {
            let open = try db.openAlertStates().filter { $0.key.code == rule.code }
            try db.apply(serviceEngine.evaluate([e], open: open, now: now), now: now)
            localAlerts = try db.alerts(AlertFilter(code: rule.code, updatedSince: Int64(now.timeIntervalSince1970) - 86_400,
                                                    limit: 50)).map(Self.apiAlert)
            localKnown = true
        } catch { lastError = "\(error)" }
    }

    static func apiAlert(_ r: AlertRow) -> APIAlert {
        APIAlert(id: r.id, code: r.code, level: r.level, deviceSerial: r.deviceSerial, params: r.params, raisedAt: r.raisedAt,
                 resolvedAt: r.resolvedAt, status: r.status, startedAt: r.startedAt, ackedAt: r.ackedAt, mutedUntil: r.mutedUntil,
                 muteKind: r.muteKind, clearingSince: r.clearingSince, parentID: r.parentID, updatedAt: r.updatedAt)
    }

    private func merge(now: Date) {
        var all = apiAlerts + localAlerts
        if var s = simulation {
            // Dev: `-SunPulseSimulateAckAfter <s>` presses "acknowledge" on the simulated alert.
            if let after = s.ackAfter, s.base.ackedAt == nil, now >= s.launched.addingTimeInterval(after) {
                s.change(s.base.id) { $0.ackedAt = Int64(now.timeIntervalSince1970); $0.status = "acknowledged" }
                simulation = s
                Self.devLog("simulated alert acknowledged")
            }
            all += s.alerts(now: now)
        }
        let sorted = all.sorted { ($0.raisedAt, $0.id) > ($1.raisedAt, $1.id) }
        if sorted != alerts { alerts = sorted }
    }

    // MARK: Actions

    func acknowledge(_ a: APIAlert, client: SunPulseAPIClient) async {
        await act(a, client: client, local: { db in try db.acknowledgeAlert(id: a.id, at: Date()) },
                  sim: { $0.ackedAt = Int64(Date().timeIntervalSince1970); $0.status = "acknowledged" },
                  remote: { try await client.acknowledgeAlert(a.id) })
    }

    func mute(_ a: APIAlert, _ kind: AlertMute, client: SunPulseAPIClient) async {
        let until = kind.until(now: Date(), timeZone: .current)
        await act(a, client: client, local: { db in try db.muteAlert(id: a.id, kind: kind, until: until, at: Date()) },
                  sim: { $0.muteKind = kind.rawValue; $0.mutedUntil = until.map { Int64($0.timeIntervalSince1970) } },
                  remote: { try await client.muteAlert(a.id, kind: kind.rawValue) })
    }

    func unmute(_ a: APIAlert, client: SunPulseAPIClient) async {
        await act(a, client: client, local: { db in try db.unmuteAlert(id: a.id, at: Date()) },
                  sim: { $0.muteKind = nil; $0.mutedUntil = nil },
                  remote: { try await client.unmuteAlert(a.id) })
    }

    private func act(_ a: APIAlert, client: SunPulseAPIClient, local: (SunPulseDatabase) throws -> Bool,
                     sim: (inout APIAlert) -> Void, remote: () async throws -> APIAlert?) async {
        let now = Date()
        if a.id < 0 {
            simulation?.change(a.id, sim)
        } else if a.code == AlertEvent.Code.serviceStopped.rawValue {
            if let db = SiteStore.shared.db { _ = try? local(db) }
            judgeService(reachable: true, now: now)
        } else {
            do {
                if let updated = try await remote(), let i = apiAlerts.firstIndex(where: { $0.id == updated.id }) {
                    apiAlerts[i] = updated
                }
                lastError = nil
            } catch { lastError = "\(error)" }
        }
        merge(now: now)
    }

    // MARK: Notifications

    private func notify(now: Date) {
        let p = prefs
        var state = notifierState
        let notes = AlertNotifier.decide(alerts, listKnown: apiKnown && localKnown, prefs: p, now: now, state: &state)
        if state != notifierState { notifierState = state; Self.saveState(state) }
        guard !notes.isEmpty else { return }
        for n in notes {
            Self.devLog("notify id=\(n.alertID) kind=\(n.kind.rawValue) level=\(n.level) sound=\(n.sound) minutes=\(n.minutes.map(String.init) ?? "-")")
        }
        let byID = Dictionary(alerts.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        ensureDelegate()
        let center = UNUserNotificationCenter.current()
        let post = {
            for n in notes {
                guard let a = byID[n.alertID] else { continue }
                let c = UNMutableNotificationContent()
                switch n.kind {
                case .recovered:
                    c.title = L("alerts.notify.recovered")
                    c.body = self.message(a) + " · " + String(format: L("alerts.notify.recoveredAfter"),
                                                                    AlertEvent.duration(minutes: n.minutes ?? 0, locale: uiLocale))
                case .new, .reminder:
                    c.title = n.level == "critical" ? L("alerts.level.critical") : L("alerts.level.warning")
                    if n.kind == .reminder { c.title += " · " + L("alerts.notify.reminder") }
                    c.body = self.message(a)
                }
                c.sound = n.sound ? .default : nil
                c.threadIdentifier = "sunpulse.alerts"
                c.userInfo = ["alertID": a.id]
                c.interruptionLevel = n.level == "critical" && n.kind != .recovered ? .timeSensitive : .active
                center.add(UNNotificationRequest(identifier: "alert-\(a.id)-\(n.kind.rawValue)-\(Int(now.timeIntervalSince1970))",
                                                 content: c, trigger: nil))
            }
        }
        if askedPermission { post(); return }
        askedPermission = true
        // First use: macOS asks once; afterwards the user's choice in System Settings applies.
        Task { @MainActor in
            await NotificationAuth.shared.refresh()
            if NotificationAuth.shared.status == .notDetermined { await NotificationAuth.shared.request() }
            post()
        }
    }

    private func ensureDelegate() {
        guard delegate == nil else { return }
        let d = NotificationDelegate()
        delegate = d
        UNUserNotificationCenter.current().delegate = d
    }

    func message(_ a: APIAlert) -> String {
        guard let code = AlertEvent.Code(rawValue: a.code) else { return a.code }
        var p = a.params
        // Durations grow while the alert is open; the stored value is from its last update.
        if p["minutes"] != nil, a.code != AlertEvent.Code.panelLowOutput.rawValue { p["minutes"] = String(a.minutes(now: Date())) }
        return AlertEvent(code: code, level: AlertEvent.Level(rawValue: a.level) ?? .info, deviceSerial: a.deviceSerial,
                          params: p).message(locale: uiLocale)
    }

    /// Dev builds: notification decisions go to "SunPulse Dev/alert-notify.log" (codes only, no data).
    static func devLog(_ line: String) {
        #if DEBUG || SUNPULSE_DEV
        let url = SiteStore.configURL.deletingLastPathComponent().appendingPathComponent("alert-notify.log")
        let text = ISO8601DateFormatter().string(from: Date()) + " " + line + "\n"
        if let h = try? FileHandle(forWritingTo: url) { h.seekToEndOfFile(); h.write(Data(text.utf8)); try? h.close() }
        else { try? Data(text.utf8).write(to: url) }
        #endif
    }

    static func loadState() -> AlertNotifier.State {
        guard let d = UserDefaults.standard.data(forKey: stateKey),
              let s = try? JSONDecoder().decode(AlertNotifier.State.self, from: d) else { return .init() }
        return s
    }
    static func saveState(_ s: AlertNotifier.State) {
        if let d = try? JSONEncoder().encode(s) { UserDefaults.standard.set(d, forKey: stateKey) }
    }
}

/// Banners also while the app is in front; clicking one opens the alerts page.
final class NotificationDelegate: NSObject, UNUserNotificationCenterDelegate, @unchecked Sendable {
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list, .sound])
    }
    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                NotificationCenter.default.post(name: .sunPulseOpenAlerts, object: nil)
                MainWindow.show()
            }
        }
        completionHandler()
    }
}

extension Notification.Name {
    static let sunPulseOpenAlerts = Notification.Name("SunPulseOpenAlerts")
}

/// Dev builds only: `-SunPulseSimulateAlert gateway.offline:16` adds a local alert whose condition
/// began 16 minutes before launch (critical: past the 15-minute stage). It recovers after
/// `-SunPulseSimulateRecoverAfter` seconds (default 120) and resolves 30 s later (the real
/// debounce is 5 minutes). Never touches sunpulsed or the database.
struct Simulation {
    var base: APIAlert
    var launched: Date
    var recoverAfter: TimeInterval
    var ackAfter: TimeInterval?
    static let debounce: TimeInterval = 30

    static func fromArguments() -> Simulation? {
        guard let spec = UserDefaults.standard.string(forKey: "SunPulseSimulateAlert") else { return nil }
        let parts = spec.split(separator: ":")
        let code = String(parts.first ?? "gateway.offline")
        let minutes = parts.count > 1 ? Double(parts[1]) ?? 16 : 16
        let now = Date()
        let recover = UserDefaults.standard.object(forKey: "SunPulseSimulateRecoverAfter") as? Double
            ?? Double(UserDefaults.standard.string(forKey: "SunPulseSimulateRecoverAfter") ?? "") ?? 120
        let start = Int64(now.timeIntervalSince1970 - minutes * 60)
        let critical = code != "gateway.offline" || minutes >= 15
        return Simulation(base: APIAlert(id: -1, code: code, level: critical ? "critical" : "warning", params: ["minutes": String(Int(minutes))],
                                         raisedAt: start + 300, status: critical ? "active" : "pending", startedAt: start,
                                         updatedAt: Int64(now.timeIntervalSince1970)),
                          launched: now, recoverAfter: recover,
                          ackAfter: Double(UserDefaults.standard.string(forKey: "SunPulseSimulateAckAfter") ?? ""))
    }

    func alerts(now: Date) -> [APIAlert] {
        var a = base
        let recovered = launched.addingTimeInterval(recoverAfter)
        if now >= recovered {
            a.clearingSince = Int64(recovered.timeIntervalSince1970)
            if now.timeIntervalSince(recovered) >= Self.debounce {
                a.resolvedAt = a.clearingSince; a.status = "resolved"; a.clearingSince = nil
            }
        }
        return [a]
    }

    mutating func change(_ id: Int64, _ f: (inout APIAlert) -> Void) { if id == base.id { f(&base) } }
}
