import AppKit
import SunPulseKit

/// Dock icon only while one of our windows is open (setting "hide the Dock icon when the window is
/// closed", default on). Closing the last window leaves the menu bar item; opening any window —
/// the main window from the menu bar, Launchpad or Finder, the About panel — brings the icon back.
@MainActor
enum DockIcon {
    /// Remembered across launches: was the main window open when we last saw it?
    static let windowOpenKey = "SunPulseMainWindowOpen"
    /// Written just before an automatic update quits, read (and cleared) by the relaunch.
    static let updateRelaunchKey = "SunPulseUpdateRelaunchAt"

    static var enabled: Bool { SiteStore.shared.settings.hideDockWhenClosed }
    static var menuBarIconShown: Bool { UserDefaults.standard.object(forKey: MenuBarKeys.show) as? Bool ?? true }

    /// The first main window of this launch is closed again at once (login-item start in the menu bar).
    static var suppressFirstWindow = false
    private static var observers: [NSObjectProtocol] = []

    static func appWindows(excluding closing: NSWindow? = nil) -> [NSWindow] {
        NSApp.windows.filter { w in
            w !== closing && DockPolicy.countsAsAppWindow(className: String(describing: type(of: w)), isVisible: w.isVisible,
                                                          isMiniaturized: w.isMiniaturized, level: w.level.rawValue)
        }
    }

    /// Re-evaluate after a window opened or closed, or the setting changed.
    static func update(excluding closing: NSWindow? = nil) {
        let open = appWindows(excluding: closing)
        let mode = DockPolicy.mode(enabled: enabled, menuBarIconShown: menuBarIconShown, appWindowsOpen: open.count)
        switch mode {
        case .regular:
            if NSApp.activationPolicy() != .regular { NSApp.setActivationPolicy(.regular) }
        case .accessory:
            // Nothing of ours is on screen, so no other window can come forward with the switch.
            if NSApp.activationPolicy() != .accessory { NSApp.setActivationPolicy(.accessory) }
        }
    }

    /// Before showing a window: Dock icon first, then activate, so the window can become key.
    static func becomeRegular() {
        if NSApp.activationPolicy() != .regular { NSApp.setActivationPolicy(.regular) }
    }

    static func noteMainWindow(open: Bool) { UserDefaults.standard.set(open, forKey: windowOpenKey) }

    /// Called from applicationWillFinishLaunching (the launch Apple event is only available then).
    static func prepareLaunch() {
        let d = UserDefaults.standard
        let event = NSAppleEventManager.shared().currentAppleEvent
        let loginEvent = event?.eventID == kAEOpenApplication
            && event?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
        #if DEBUG || SUNPULSE_DEV
        let forced = d.bool(forKey: "SunPulseSimulateLoginLaunch") // Dev: test the login-item path
        #else
        let forced = false
        #endif
        let updateAt = d.double(forKey: updateRelaunchKey)
        d.removeObject(forKey: updateRelaunchKey)
        let afterUpdate = updateAt > 0 && Date().timeIntervalSince1970 - updateAt < 300
        let show = DockPolicy.showWindowAtLaunch(enabled: enabled, menuBarIconShown: menuBarIconShown,
                                                 launchedAtLogin: loginEvent || forced, relaunchedAfterUpdate: afterUpdate,
                                                 windowWasOpen: d.object(forKey: windowOpenKey) as? Bool)
        if !show {
            suppressFirstWindow = true
            NSApp.setActivationPolicy(.accessory)
        }
    }

    static func startObserving() {
        guard observers.isEmpty else { return }
        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: .main) { n in
            let w = n.object as? NSWindow
            MainActor.assumeIsolated {
                if let w, w === MainWindow.current { noteMainWindow(open: false) }
                update(excluding: w)
                // AppKit may still be tearing the window down: check again once it is gone.
                DispatchQueue.main.async { update() }
            }
        })
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didBecomeMainNotification, NSWindow.didDeminiaturizeNotification] {
            observers.append(nc.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { update() }
            })
        }
        // An About panel or alert ordered front without becoming key still counts.
        observers.append(nc.addObserver(forName: NSApplication.didUpdateNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                if NSApp.activationPolicy() == .accessory, !appWindows().isEmpty { update() }
            }
        })
    }
}
