import AppKit
import Observation
import SwiftUI
import UserNotifications

/// System notification permission: what macOS says now, asking for it, and the way to System
/// Settings when it was turned down. macOS shows its own prompt at most once per app; after that
/// only System Settings › Notifications can change it.
@MainActor @Observable
final class NotificationAuth {
    static let shared = NotificationAuth()

    enum Status: String { case unknown, notDetermined, denied, authorized, provisional }
    private(set) var status: Status = .unknown
    private(set) var alertStyle: UNAlertStyle = .none
    private(set) var lastTest: Date?
    /// Asked once this launch from the alerts page (macOS would not show the prompt twice anyway).
    @ObservationIgnored private var askedThisLaunch = false
    @ObservationIgnored private var observer: NSObjectProtocol?

    var allowed: Bool { status == .authorized || status == .provisional }

    init() {
        // Back from System Settings: read the choice again.
        observer = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil,
                                                          queue: .main) { _ in
            Task { @MainActor in await NotificationAuth.shared.refresh() }
        }
    }

    func refresh() async {
        let s = await UNUserNotificationCenter.current().notificationSettings()
        alertStyle = s.alertStyle
        switch s.authorizationStatus {
        case .notDetermined: status = .notDetermined
        case .denied: status = .denied
        case .authorized, .ephemeral: status = .authorized
        case .provisional: status = .provisional
        @unknown default: status = .unknown
        }
        AlertCenter.devLog("notification settings status=\(status.rawValue) style=\(alertStyle.rawValue)")
    }

    /// Shows the macOS prompt if the user has not decided yet. Never answers it for them.
    func request() async {
        askedThisLaunch = true
        do {
            let granted = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])
            AlertCenter.devLog("notification permission granted=\(granted)")
        } catch {
            AlertCenter.devLog("notification permission error=\((error as NSError).code)")
        }
        await refresh()
    }

    /// The alerts page asks by itself once, while the choice is still open.
    func requestIfUndecided() async {
        await refresh()
        guard status == .notDetermined, !askedThisLaunch else { return }
        await request()
    }

    /// System Settings › Notifications, on SunPulse's page.
    func openSystemSettings() {
        let id = Bundle.main.bundleIdentifier ?? "app.sunpulse"
        let urls = ["x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=\(id)",
                    "x-apple.systempreferences:com.apple.Notifications-Settings.extension"]
        for u in urls { if let url = URL(string: u), NSWorkspace.shared.open(url) { return } }
    }

    func sendTest() {
        let c = UNMutableNotificationContent()
        c.title = L("notif.test.title")
        c.body = L("notif.test.body")
        c.sound = .default
        c.threadIdentifier = "sunpulse.alerts"
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "test-\(Int(Date().timeIntervalSince1970))",
                                                                     content: c, trigger: nil))
        lastTest = Date()
    }
}

/// Permission state with the matching action; on top of the alerts page and in Settings › 预警通知.
struct NotificationPermissionCard: View {
    var compact = false
    @State private var auth = NotificationAuth.shared
    @State private var showSteps = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: icon).foregroundStyle(color).font(.system(size: 15, weight: .medium))
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.system(size: 13)).foregroundStyle(.primary)
                    Text(detail).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                actions
            }
            if (auth.status == .denied && !compact) || showSteps {
                Text(L("notif.steps")).font(.system(size: 11)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    .padding(.leading, 24)
            }
        }
        .task { await auth.refresh() }
    }

    @ViewBuilder var actions: some View {
        switch auth.status {
        case .notDetermined:
            Button(L("notif.enable")) { Task { await auth.request() } }.nativeButton(prominent: true)
        case .denied:
            HStack(spacing: 8) {
                if compact {
                    Button(showSteps ? L("notif.steps.hide") : L("notif.steps.show")) { showSteps.toggle() }.buttonStyle(.link)
                }
                Button(L("notif.openSettings")) { auth.openSystemSettings() }.nativeButton(prominent: true)
            }
        case .authorized, .provisional:
            HStack(spacing: 8) {
                if auth.lastTest != nil { Text(L("notif.test.sent")).font(.caption).foregroundStyle(T.export) }
                Button(L("notif.test")) { auth.sendTest() }.nativeButton()
                Button(showSteps ? L("notif.steps.hide") : L("notif.steps.show")) { showSteps.toggle() }.buttonStyle(.link)
            }
        case .unknown:
            ProgressView().controlSize(.small)
        }
    }

    var icon: String {
        switch auth.status {
        case .authorized, .provisional: "bell.badge.fill"
        case .denied: "bell.slash.fill"
        default: "bell"
        }
    }
    var color: Color {
        switch auth.status {
        case .authorized, .provisional: auth.alertStyle == .none ? T.warn : T.export
        case .denied: T.alert
        default: T.warn
        }
    }
    var title: String {
        switch auth.status {
        case .notDetermined: L("notif.status.notDetermined")
        case .denied: L("notif.status.denied")
        case .authorized: auth.alertStyle == .none ? L("notif.status.silent") : L("notif.status.authorized")
        case .provisional: L("notif.status.provisional")
        case .unknown: L("notif.status.checking")
        }
    }
    var detail: String {
        switch auth.status {
        case .notDetermined: L("notif.detail.notDetermined")
        case .denied: L("notif.detail.denied")
        case .authorized: auth.alertStyle == .none ? L("notif.detail.silent") : L("notif.detail.authorized")
        case .provisional: L("notif.detail.provisional")
        case .unknown: ""
        }
    }
}
