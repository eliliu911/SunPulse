import AppKit
import SunPulseKit

/// App version from Info.plist (packaged app) or SunPulseVersion (swift run).
enum AppVersion {
    static var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? SunPulseVersion.version
    }
    /// Build number (yyyyMMddHHmm) from the packaged app; "dev" when run with swift run.
    static var build: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "dev"
    }
    static var display: String { "\(version) (\(build))" }

    @MainActor static func showAboutPanel() {
        var options: [NSApplication.AboutPanelOptionKey: Any] = [
            .applicationName: "SunPulse",
            .applicationVersion: version,
            .version: build,
        ]
        if let icon = NSApp.applicationIconImage { options[.applicationIcon] = icon }
        NSApp.orderFrontStandardAboutPanel(options: options)
        NSApp.activate(ignoringOtherApps: true)
    }
}
