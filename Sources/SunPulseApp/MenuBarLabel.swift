import AppKit
import SwiftUI
import SunPulseClient
import SunPulseKit

/// Menu bar settings, all in `@AppStorage` so changes apply immediately.
enum MenuBarKeys {
    static let show = "menuBar.show"
    static let preset = "menuBar.preset"
    static let icon = "menuBar.icon"
    static let colored = "menuBar.colored"
    static let decimals = "menuBar.decimals"
    static let showUnit = "menuBar.showUnit"
    static let nightIconOnly = "menuBar.nightIconOnly"
    static let showData = "menuBar.showData"
    static let all = [show, preset, icon, colored, decimals, showUnit, nightIconOnly, showData]
}

extension MenuBarPreset {
    var title: String {
        switch self {
        case .iconOnly: L("menuBar.preset.iconOnly")
        case .solar: L("menuBar.preset.solar")
        case .solarHome: L("menuBar.preset.solarHome")
        case .grid: L("menuBar.preset.grid")
        case .solarToday: L("menuBar.preset.solarToday")
        case .todaySolar: L("menuBar.preset.todaySolar")
        case .selfSufficiency: L("menuBar.preset.selfSufficiency")
        case .compact: L("menuBar.preset.compact")
        }
    }
}

extension MenuBarIcon {
    var title: String {
        switch self {
        case .sun: L("menuBar.icon.sun")
        case .bolt: L("menuBar.icon.bolt")
        case .app: L("menuBar.icon.app")
        case .none: L("menuBar.icon.none")
        }
    }
}

/// Shows the pre-rendered status item image. Rendering happens outside `body` (in `MenuBarImage`);
/// rendering inside the label's body makes MenuBarExtra re-request updates in a loop.
struct MenuBarLabel: View {
    var store: MenuBarImage
    var body: some View {
        Image(nsImage: store.image).accessibilityLabel(store.accessibilityText)
    }
}

/// Renders the menu bar image when the model's values or the menu bar settings change.
@MainActor @Observable
final class MenuBarImage {
    private(set) var image: NSImage = NSImage(systemSymbolName: "sun.max.fill", accessibilityDescription: "SunPulse")!
    private(set) var accessibilityText = "SunPulse"
    /// Mirrors `menuBar.show` (Settings → Menu bar).
    private(set) var show = UserDefaults.standard.object(forKey: MenuBarKeys.show) as? Bool ?? true
    @ObservationIgnored private var lastKey = ""
    @ObservationIgnored private weak var model: AppModel?
    @ObservationIgnored private var observer: NSObjectProtocol?
    @ObservationIgnored private var timer: Timer?

    func attach(_ model: AppModel) {
        guard self.model == nil else { return }
        self.model = model
        observer = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil,
                                                          queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        // The model polls every few seconds; checking once a second keeps the item current cheaply.
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        refresh()
    }

    static var options: (MenuBarOptions, Bool) {
        let d = UserDefaults.standard
        func bool(_ k: String, _ def: Bool) -> Bool { d.object(forKey: k) == nil ? def : d.bool(forKey: k) }
        let o = MenuBarOptions(preset: MenuBarPreset(rawValue: d.string(forKey: MenuBarKeys.preset) ?? "") ?? .solar,
                               icon: MenuBarIcon(rawValue: d.string(forKey: MenuBarKeys.icon) ?? "") ?? .sun,
                               decimals: d.object(forKey: MenuBarKeys.decimals) == nil ? 2 : d.integer(forKey: MenuBarKeys.decimals),
                               showUnit: bool(MenuBarKeys.showUnit, true),
                               nightIconOnly: bool(MenuBarKeys.nightIconOnly, true),
                               showData: bool(MenuBarKeys.showData, true))
        return (o, bool(MenuBarKeys.colored, false))
    }

    func refresh() {
        let wantShow = UserDefaults.standard.object(forKey: MenuBarKeys.show) as? Bool ?? true
        if wantShow != show { show = wantShow }
        guard let model else { return }
        let (o, colored) = Self.options
        let content = MenuBarFormat.content(model.menuBarInput, o)
        let red = content.alertLevel.redVisible(now: Date(), reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        // Red and the yellow dot need a coloured (non-template) image: pick the text colour for the
        // menu bar's appearance ourselves then.
        let dark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let key = "\(content)|\(o)|\(colored)|\(red)|\(dark)"
        guard key != lastKey else { return }
        lastKey = key
        image = MenuBarRenderer.image(content, icon: o.icon, colored: colored, red: red, dark: dark)
        let level: String = switch content.alertLevel {
        case .none: ""
        case .warning: " · " + L("alerts.level.warning")
        case .critical(let acked): " · " + L("alerts.level.critical") + (acked ? "" : " · " + L("alerts.unacknowledged"))
        }
        accessibilityText = "SunPulse " + content.plain(icon: o.icon) + level
            + (content.alert ? " · " + String(format: L("menuBar.alerts"), model.unresolvedAlerts) : "")
    }
}

extension AppModel {
    var menuBarInput: MenuBarInput {
        let running = connection == .online || connection == .gatewayOffline || connection == .connecting
        return MenuBarInput(pvKW: live?.pvKW, loadKW: live?.loadKW, gridKW: live?.gridKW, todayPVKWh: today?.pvKWh,
                            selfSufficiency: today.flatMap(EnergyRatios.selfSufficiency), serviceRunning: running,
                            ratedKW: ratedKW, phase: dayPhase(),
                            openAlerts: unresolvedAlerts)
            .with(alert: alertCenter.menuBarAlert)
    }
}

/// One line of menu bar content: icon and text share a baseline, numbers use monospaced digits.
/// `tint` nil = colour by tone (coloured mode); otherwise a single colour.
struct MenuBarLine: View {
    var content: MenuBarContent
    var icon: MenuBarIcon
    var tint: Color?

    var body: some View {
        // One baseline for icon and numbers: SF Symbols carry a text baseline; the app glyph (an
        // image) is aligned to it explicitly.
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            ForEach(Array(content.pieces.enumerated()), id: \.offset) { _, piece in
                switch piece {
                case .icon: iconView
                case .symbol(let name, let tone):
                    Image(systemName: name).font(.system(size: 11, weight: .semibold)).foregroundStyle(color(tone))
                case .text(let t, let tone):
                    Text(t).font(.system(size: 13, weight: .medium).monospacedDigit()).foregroundStyle(color(tone))
                }
            }
        }
        .frame(height: 18)
        .padding(.trailing, content.alertLevel == .warning ? 5 : 0)
        .overlay(alignment: .bottomTrailing) {
            // Warning: a yellow dot at the bottom right (critical turns the whole item red instead).
            if content.alertLevel == .warning {
                Circle().fill(Color(nsColor: NSColor(hex: 0xFFC400))).frame(width: 6, height: 6).offset(y: -1)
            }
        }
        .fixedSize()
        .opacity(content.dimmed && content.alertLevel == .none ? 0.4 : 1)
    }

    @ViewBuilder var iconView: some View {
        switch icon {
        case .app:
            Image(nsImage: MenuBarRenderer.appGlyph).resizable().renderingMode(.template)
                .frame(width: 15, height: 15).foregroundStyle(color(.solar))
                .alignmentGuide(.firstTextBaseline) { d in d.height - 2.5 }
        case .bolt:
            Image(systemName: content.dimmed ? "bolt.slash.fill" : "bolt.fill")
                .font(.system(size: 13, weight: .semibold)).foregroundStyle(color(.solar))
        case .sun, .none:
            Image(systemName: content.dimmed ? "sun.max.trianglebadge.exclamationmark" : content.phase.symbol)
                .font(.system(size: 13, weight: .semibold)).foregroundStyle(color(.solar))
        }
    }

    func color(_ tone: MenuBarContent.Tone) -> Color {
        if let tint { return tint }
        switch tone {
        case .solar: return Color(nsColor: NSColor(hex: 0xF5B841))
        case .home: return Color(nsColor: NSColor(hex: 0x4EA8FF))
        case .importing: return Color(nsColor: NSColor(hex: 0xA084FF))
        case .exporting: return Color(nsColor: NSColor(hex: 0x35D99A))
        case .neutral: return Color(nsColor: NSColor(hex: 0x97A2BB))
        }
    }
}

@MainActor
enum MenuBarRenderer {
    /// Renders the line to an 18 pt image. Monochrome images are templates, so the system tints them
    /// like other menu bar icons (light / dark menu bar, highlighted state).
    static func image(_ content: MenuBarContent, icon: MenuBarIcon, colored: Bool, red: Bool = false, dark: Bool = true) -> NSImage {
        // Template (system-tinted) unless something must stay coloured: user's coloured mode, red, the yellow dot.
        let template = !colored && !red && content.alertLevel != .warning
        let tint: Color? = red ? Color(nsColor: NSColor(hex: 0xFF3B30)) : colored ? nil : template ? .black : (dark ? .white : .black)
        let view = MenuBarLine(content: content, icon: icon, tint: tint)
        let r = ImageRenderer(content: view)
        r.scale = NSScreen.main?.backingScaleFactor ?? 2
        let img = r.nsImage ?? NSImage(systemSymbolName: "sun.max.fill", accessibilityDescription: nil)!
        img.isTemplate = template
        // Debug aid for screenshots: `--args -SunPulseMenuBarDump /path/to.png` writes the rendered image.
        if let path = UserDefaults.standard.string(forKey: "SunPulseMenuBarDump"),
           let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) {
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
        }
        return img
    }

    /// The app icon as a single-colour glyph (its alpha channel).
    static let appGlyph: NSImage = {
        let src = NSApp.applicationIconImage ?? NSImage(systemSymbolName: "sun.max.fill", accessibilityDescription: nil)!
        let img = NSImage(size: NSSize(width: 32, height: 32))
        img.lockFocus()
        src.draw(in: NSRect(x: 0, y: 0, width: 32, height: 32))
        img.unlockFocus()
        img.isTemplate = true
        return img
    }()
}

/// Settings preview on simulated dark and light menu bars.
struct MenuBarPreview: View {
    @Environment(AppModel.self) private var model
    var options: MenuBarOptions
    var colored: Bool
    var body: some View {
        let content = MenuBarFormat.content(model.menuBarInput, options)
        HStack(spacing: 12) {
            bar(content, dark: true)
            bar(content, dark: false)
        }
    }
    func bar(_ content: MenuBarContent, dark: Bool) -> some View {
        HStack(spacing: 14) {
            Image(systemName: "wifi").foregroundStyle(dark ? .white.opacity(0.85) : .black.opacity(0.8))
            MenuBarLine(content: content, icon: options.icon, tint: colored ? nil : (dark ? .white : .black))
            Text("20:58").font(.system(size: 13, weight: .medium)).foregroundStyle(dark ? .white.opacity(0.85) : .black.opacity(0.8))
        }
        .padding(.horizontal, 12).frame(height: 26)
        .frame(maxWidth: .infinity)
        .background(RoundedRectangle(cornerRadius: 7).fill(dark ? Color(white: 0.13) : Color(white: 0.93)))
        .overlay(alignment: .bottomLeading) {
            Text(dark ? L("menuBar.preview.dark") : L("menuBar.preview.light")).font(.system(size: 9))
                .foregroundStyle(T.text3).padding(.leading, 6).offset(y: 14)
        }
    }
}

/// Settings → Menu bar.
struct MenuBarSettingsSection: View {
    @AppStorage(MenuBarKeys.show) private var show = true
    @AppStorage(MenuBarKeys.preset) private var preset: MenuBarPreset = .solar
    @AppStorage(MenuBarKeys.icon) private var icon: MenuBarIcon = .sun
    @AppStorage(MenuBarKeys.colored) private var colored = false
    @AppStorage(MenuBarKeys.decimals) private var decimals = 2
    @AppStorage(MenuBarKeys.showUnit) private var showUnit = true
    @AppStorage(MenuBarKeys.nightIconOnly) private var nightIconOnly = true
    @AppStorage(MenuBarKeys.showData) private var showData = true

    var body: some View {
        Section(L("menuBar.title")) {
            Toggle(L("menuBar.show"), isOn: $show)
                .onChange(of: show) { _, _ in DispatchQueue.main.async { DockIcon.update() } }
            Toggle(L("menuBar.hideDock"), isOn: Binding(get: { SiteStore.shared.settings.hideDockWhenClosed },
                                                        set: { v in
                                                            SiteStore.shared.set(SiteSettings.Key.hideDockWhenClosed, v ? nil : "0")
                                                            DockIcon.update()
                                                        }))
                .disabled(!show)
            Text(LD(show ? "menuBar.hideDock.note" : "menuBar.hideDock.needsIcon")).font(.caption).foregroundStyle(T.text3)
            Toggle(L("menuBar.showData"), isOn: $showData).disabled(!show)
            Group {
                Picker(L("menuBar.content"), selection: $preset) {
                    ForEach(MenuBarPreset.allCases) { Text($0.title).tag($0) }
                }
                .borderlessMenu().formRow(L("menuBar.content"))
                .disabled(!showData)
                Picker(L("menuBar.icon"), selection: $icon) {
                    ForEach(MenuBarIcon.allCases) { Text($0.title).tag($0) }
                }
                .borderlessMenu().formRow(L("menuBar.icon"))
                Picker(L("menuBar.coloring"), selection: $colored) {
                    Text(L("menuBar.coloring.mono")).tag(false)
                    Text(L("menuBar.coloring.color")).tag(true)
                }
                .pickerStyle(.segmented)
                .borderlessMenu().formRow(L("menuBar.coloring"))
                Picker(L("menuBar.decimals"), selection: $decimals) {
                    Text("0").tag(0); Text("1").tag(1); Text("2").tag(2)
                }
                .pickerStyle(.segmented)
                .borderlessMenu().formRow(L("menuBar.decimals"))
                Toggle(L("menuBar.showUnit"), isOn: $showUnit)
                Toggle(L("menuBar.nightIconOnly"), isOn: $nightIconOnly)
                VStack(alignment: .leading, spacing: 4) {
                    Text(L("menuBar.preview")).font(.caption).foregroundStyle(T.text2)
                    MenuBarPreview(options: MenuBarOptions(preset: preset, icon: icon, decimals: decimals,
                                                           showUnit: showUnit, nightIconOnly: nightIconOnly,
                                                           showData: showData),
                                   colored: colored)
                        .padding(.bottom, 14)
                    Text(L("menuBar.dimmedNote")).font(.caption).foregroundStyle(T.text3)
                }
            }
            .disabled(!show)
        }
    }
}
