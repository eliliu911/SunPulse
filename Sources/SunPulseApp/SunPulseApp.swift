import AppKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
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

    var body: some Scene {
        WindowGroup(id: "main") {
            RootView()
                .environment(model)
                .task { model.start() }
                .frame(minWidth: 900, minHeight: 620)
        }
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button(L("menu.about")) { AppVersion.showAboutPanel() }
            }
        }
        MenuBarExtra {
            MenuBarView().environment(model).task { model.start() }
        } label: {
            Image(systemName: "sun.max.fill")
            Text(model.live.map { $0.pvKW.kW } ?? "—")
        }
        .menuBarExtraStyle(.window)
    }
}
