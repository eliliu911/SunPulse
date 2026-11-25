import AppKit
import SwiftUI

/// The one main window. Everything that "opens SunPulse" — the Dock icon, the menu bar's Open
/// button, a relaunch after an update — goes through `show()`: bring the existing window back
/// (un-minimise, front, activate) and only create one when there is none.
@MainActor
enum MainWindow {
    static let autosaveName = "SunPulseMainWindow"
    /// The live main window (set by `WindowChrome` when the content lands in it).
    static weak var current: NSWindow?
    /// SwiftUI's `openWindow(id: "main")`, registered by views that have the environment value.
    static var open: (() -> Void)?

    static var exists: Bool { current.map { $0.isVisible || $0.isMiniaturized } ?? false }

    static func show() {
        DockIcon.becomeRegular() // the Dock icon first, or the window cannot become key
        DockIcon.noteMainWindow(open: true)
        if let w = current, exists {
            if w.isMiniaturized { w.deminiaturize(nil) }
            w.makeKeyAndOrderFront(nil)
        } else {
            open?()
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    /// Called once per hosting window. A second main window (should never happen with the single
    /// `Window` scene, but restored state from older versions could bring one) is closed in favour
    /// of the existing one. Returns false when `w` was closed.
    static func adopt(_ w: NSWindow) -> Bool {
        if let c = current, c !== w, exists {
            DispatchQueue.main.async { w.close(); show() }
            return false
        }
        current = w
        if DockIcon.suppressFirstWindow {
            // Login-item start with the window closed last time: stay in the menu bar.
            DockIcon.suppressFirstWindow = false
            w.alphaValue = 0
            DispatchQueue.main.async { w.close(); w.alphaValue = 1; DockIcon.update() }
        } else {
            DockIcon.noteMainWindow(open: true)
            DockIcon.update()
        }
        w.isRestorable = false               // no window restoration (it stacked windows up)…
        w.setFrameAutosaveName(autosaveName)  // …but the position and size are remembered
        return true
    }
}

/// Registers `openWindow(id: "main")` for `MainWindow.show()`.
struct MainWindowOpener: ViewModifier {
    @Environment(\.openWindow) private var openWindow
    func body(content: Content) -> some View {
        content.onAppear { MainWindow.open = { openWindow(id: "main") } }
    }
}
