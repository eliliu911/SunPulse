import Foundation

/// When the app shows a Dock icon. With "hide the Dock icon when the window is closed" on, the app
/// lives in the menu bar while none of its own windows is open (main window, About, alerts…) and
/// gets its Dock icon back as soon as one is. Pure decisions; AppKit glue is in the app.
public enum DockPolicy {
    public enum Mode: Equatable, Sendable { case regular, accessory }

    /// - enabled: the setting (default on).
    /// - menuBarIconShown: without a menu bar icon the app must keep its Dock icon, or it could not be reached.
    /// - appWindowsOpen: visible or minimised windows of our own (see `countsAsAppWindow`).
    public static func mode(enabled: Bool, menuBarIconShown: Bool, appWindowsOpen: Int) -> Mode {
        guard enabled, menuBarIconShown else { return .regular }
        return appWindowsOpen > 0 ? .regular : .accessory
    }

    /// Windows that are not "a window the user opened": the menu bar item and its popover, menus,
    /// tooltips, popovers and other AppKit helper windows.
    public static func countsAsAppWindow(className: String, isVisible: Bool, isMiniaturized: Bool, level: Int) -> Bool {
        guard isVisible || isMiniaturized else { return false }
        let helpers = ["StatusBar", "MenuBarExtra", "PopupMenu", "Popover", "ToolTip", "Tooltip", "_NSFullScreen", "NSCarbonMenu",
                       "TUINSWindow", "NSMenuWindow", "_NSAlertPanel_Sheet"]
        if helpers.contains(where: { className.contains($0) }) { return false }
        // Normal (0), floating panels (3) and modal panels (8) count; status-bar and higher levels do not.
        return level <= 8
    }

    /// At launch: show the main window, or start in the menu bar only?
    /// A login-item launch (or the relaunch after an automatic update) restores how the user left
    /// it; opening the app by hand always shows the window.
    public static func showWindowAtLaunch(enabled: Bool, menuBarIconShown: Bool, launchedAtLogin: Bool,
                                          relaunchedAfterUpdate: Bool, windowWasOpen: Bool?) -> Bool {
        guard enabled, menuBarIconShown else { return true }
        guard launchedAtLogin || relaunchedAfterUpdate else { return true }
        return windowWasOpen ?? true
    }
}
