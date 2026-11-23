import AppKit
import SwiftUI
import SunPulseKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Held for the life of the process (the kernel releases it on exit).
    private let lock = InstanceLock(url: InstanceLock.supportFile("app.lock"))

    /// Single instance: hand over to an already running SunPulse and quit. The bundle-id check
    /// covers the packaged app; the file lock also covers `swift run` builds without a bundle id.
    func applicationWillFinishLaunching(_ notification: Notification) {
        let me = ProcessInfo.processInfo.processIdentifier
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: "app.sunpulse")
            .filter { $0.processIdentifier != me }
        var otherPID = others.first?.processIdentifier
        if otherPID == nil {
            do { try lock.acquire() } catch InstanceLock.Failure.held(let pid) { otherPID = pid ?? -1 } catch {}
        }
        guard let pid = otherPID else { return }
        if pid > 0, let other = NSRunningApplication(processIdentifier: pid) { other.activate() }
        NSLog("SunPulse is already running (pid \(pid)); activating it and quitting.")
        exit(0) // before any window or menu bar item is created
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Running from `swift run` has no Info.plist; make sure we get a Dock icon and menus.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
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

    var body: some Scene {
        WindowGroup(id: "main") {
            RootView()
                .environment(model)
                .task { model.start(); menuBarImage.attach(model) }
                .frame(minWidth: 900, minHeight: 620)
        }
        .defaultSize(width: 1440, height: 980)
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button(L("menu.about")) { AppVersion.showAboutPanel() }
            }
        }
        // isInserted bound straight to @AppStorage in the App makes SwiftUI rebuild the scene in a loop;
        // MenuBarImage mirrors the setting instead.
        MenuBarExtra(isInserted: Binding(get: { menuBarImage.show },
                                         set: { UserDefaults.standard.set($0, forKey: MenuBarKeys.show) })) {
            MenuBarView().environment(model).task { model.start() }
        } label: {
            MenuBarLabel(store: menuBarImage)
                .task { menuBarImage.attach(model); model.start() }
        }
        .menuBarExtraStyle(.window)
    }
}
