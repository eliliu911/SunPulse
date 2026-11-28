import AppKit
import SwiftUI
import SunPulseClient
import SunPulseKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    #if DEBUG || SUNPULSE_DEV
    /// Development builds use their own identity and lock, so they never take over (or get
    /// activated in place of) the user's installed app.
    static let instanceID = "app.sunpulse.dev"
    static let lockName = "app.dev.lock"
    #else
    static let instanceID = "app.sunpulse"
    static let lockName = "app.lock"
    #endif

    /// Held for the life of the process (the kernel releases it on exit).
    private let lock = InstanceLock(url: InstanceLock.supportFile(AppDelegate.lockName))

    /// Single instance: hand over to an already running SunPulse and quit. The bundle-id check
    /// covers packaged apps; the file lock also covers binaries without a bundle id.
    func applicationWillFinishLaunching(_ notification: Notification) {
        // The app's light / dark choice before any window exists: native pop-up buttons created
        // under the system appearance kept its text colour after a later switch (unreadable titles).
        (UserDefaults.standard.string(forKey: Appearance.storageKey).flatMap(Appearance.init(rawValue:)) ?? .system).applyToApp()
        let me = ProcessInfo.processInfo.processIdentifier
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: Self.instanceID)
            .filter { $0.processIdentifier != me }
        if let other = others.first {
            // The release in /Applications must not silently hand over to a build from elsewhere
            // (e.g. build/SunPulse.app): ask instead.
            let mine = Bundle.main.bundleURL.path, theirs = other.bundleURL?.path ?? "?"
            if mine.hasPrefix("/Applications/"), !theirs.hasPrefix("/Applications/"), askReplace(other, path: theirs) {
                other.terminate()
                let deadline = Date().addingTimeInterval(5)
                while !other.isTerminated && Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.1)) }
                if other.isTerminated { acquireOrQuit(); return }
            }
            handOver(to: other.processIdentifier)
        }
        acquireOrQuit()
        DockIcon.prepareLaunch()
    }

    private func acquireOrQuit() {
        do { try lock.acquire() } catch InstanceLock.Failure.held(let pid) { handOver(to: pid ?? -1) } catch {}
    }

    private func handOver(to pid: Int32) -> Never {
        if pid > 0, let other = NSRunningApplication(processIdentifier: pid) { other.activate() }
        NSLog("SunPulse is already running (pid \(pid)); activating it and quitting.")
        exit(0) // before any window or menu bar item is created
    }

    /// true = quit the other build and continue with this one.
    private func askReplace(_ other: NSRunningApplication, path: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = L("instance.devRunning.title")
        alert.informativeText = String(format: L("instance.devRunning.detail"), path)
        alert.addButton(withTitle: L("instance.devRunning.quitDev"))
        alert.addButton(withTitle: L("instance.devRunning.keep"))
        return alert.runModal() == .alertFirstButtonReturn
    }

    /// Dock icon (or `open` of the running app) brings back the one main window.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        DockIcon.becomeRegular()
        guard MainWindow.open != nil || MainWindow.exists else { NSApp.activate(ignoringOtherApps: true); return true }
        MainWindow.show()
        return false
    }

    /// The menu bar item (and its alert blinking) keeps running when the window is closed; ⌘Q quits.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Older versions saved window restoration state, which reopened every stacked window.
        UserDefaults.standard.set(false, forKey: "NSQuitAlwaysKeepsWindows")
        // Running from `swift run` has no Info.plist; make sure we get a Dock icon and menus —
        // unless this is a login-item start that stays in the menu bar.
        if !DockIcon.suppressFirstWindow {
            NSApp.setActivationPolicy(.regular)
            NSApp.activate(ignoringOtherApps: true)
        }
        DockIcon.startObserving()
        // `open SunPulse.app --args -SunPulseShowAbout YES` opens the About panel (used for screenshots).
        if UserDefaults.standard.bool(forKey: "SunPulseShowAbout") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { AppVersion.showAboutPanel() }
        }
    }
}

@main
struct SunPulseApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @State private var model = AppModel()
    @State private var menuBarImage = MenuBarImage()
    @State private var service = ServiceController()
    @State private var updater = Updater()

    var body: some Scene {
        // A single-window scene: opening it again fronts the existing window (a WindowGroup made a
        // new one each time, and window restoration brought them all back after an update).
        Window("SunPulse", id: "main") {
            RootView()
                .environment(model)
                .environment(service)
                .environment(updater)
                // Dates, pickers and charts show the site's time zone (Settings › Location).
                .environment(\.timeZone, model.siteZone)
                .environment(\.calendar, LocalDay.calendar(model.siteZone))
                .task { startBackground(); ScreenshotDemo.captureIfRequested() }
                // 900 × 600 window minimum (the 52 pt toolbar sits on top of the content height).
                .frame(minWidth: 900, minHeight: 548)
        }
        .defaultSize(width: 1280, height: 800)
        .commands {
            CommandGroup(replacing: .newItem) {} // no "New Window" (⌘N)
            CommandGroup(replacing: .appInfo) {
                Button(L("menu.about")) { AppVersion.showAboutPanel() }
            }
            CommandGroup(before: .sidebar) {
                Button(model.sidebarCompact ? L("sidebar.expand") : L("sidebar.compact")) {
                    withAnimation(.easeInOut(duration: 0.22)) { model.sidebarCompact.toggle() }
                }
                .keyboardShortcut("s", modifiers: [.control, .command])
            }
        }
        // isInserted bound straight to @AppStorage in the App makes SwiftUI rebuild the scene in a loop;
        // MenuBarImage mirrors the setting instead.
        MenuBarExtra(isInserted: Binding(get: { menuBarImage.show },
                                         set: { UserDefaults.standard.set($0, forKey: MenuBarKeys.show) })) {
            MenuBarView().environment(model).environment(updater)
                .environment(\.timeZone, model.siteZone).environment(\.calendar, LocalDay.calendar(model.siteZone))
                .task { model.start(); updater.start() }
        } label: {
            MenuBarLabel(store: menuBarImage)
                .modifier(MainWindowOpener())
                // Also when the app starts in the menu bar only (no window).
                .task { startBackground() }
        }
        .menuBarExtraStyle(.window)
    }

    /// Data, menu bar image, updates and the background service: started by whichever appears
    /// first (window or menu bar item); every step runs once.
    @MainActor private func startBackground() {
        if updater.daemonIdentity == nil {
            updater.daemonIdentity = { [model] in
                guard let s = try? await model.client().status() else { return nil }
                return (s.version, s.build)
            }
        }
        model.start(); menuBarImage.attach(model); updater.start()
        // The API answering is enough (the gateway may be unreachable for other reasons).
        if service.onlineCheck == nil {
            service.onlineCheck = { [model] in
                do { _ = try await model.client().status(); return true } catch { return false }
            }
        }
        service.bootstrapOnce()
    }
}
