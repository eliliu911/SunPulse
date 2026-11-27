import SwiftUI
import SunPulseClient

extension NavSection {
    var title: String {
        switch self {
        case .overview: L("nav.overview")
        case .panels: L("nav.panels")
        case .history: L("nav.history")
        case .alerts: L("nav.alerts")
        case .gateway: L("nav.gateway")
        case .settings: L("nav.settings")
        }
    }

    var icon: String {
        switch self {
        case .overview: "bolt.circle"
        case .panels: "square.grid.3x3.fill"
        case .history: "chart.bar.xaxis"
        case .alerts: "exclamationmark.triangle"
        case .gateway: "server.rack"
        case .settings: "gearshape"
        }
    }

    static let monitoring: [NavSection] = [.overview, .panels, .history, .alerts]
    static let system: [NavSection] = [.gateway, .settings]
}

extension Appearance {
    var title: String {
        switch self {
        case .system: L("appearance.auto")
        case .dark: L("appearance.dark")
        case .light: L("appearance.light")
        }
    }
    var symbol: String {
        switch self {
        case .system: "circle.lefthalf.filled"
        case .light: "sun.max"
        case .dark: "moon"
        }
    }
    var scheme: ColorScheme? { self == .dark ? .dark : self == .light ? .light : nil }

    /// AppKit side, so title bars, menu bar popovers, tables and sheets follow too (nil = system).
    @MainActor func applyToApp() {
        NSApp.appearance = switch self {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }
}

/// Toolbar button: icon shows the current mode; the menu checks the selected one.
struct AppearanceMenu: View {
    @AppStorage(Appearance.storageKey) private var appearance: Appearance = .system
    var body: some View {
        Menu {
            Picker(L("appearance.title"), selection: $appearance) {
                ForEach(Appearance.allCases) { Label($0.title, systemImage: $0.symbol).tag($0) }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            Label(L("appearance.title"), systemImage: appearance.symbol).labelStyle(.iconOnly)
        }
        .menuIndicator(.hidden)
        .fixedSize()
        .help(L("appearance.title"))
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var model
    private var glass = GlassReader()
    @AppStorage(Appearance.storageKey) private var appearance: Appearance = .system
    @State private var onboardingDismissed = false

    var body: some View {
        // One continuous surface: a single background behind sidebar, title bar and page header (full
        // size content, transparent title bar), no separator line or sidebar band between them.
        ZStack {
            AppBackground()
            HStack(spacing: 0) {
                // Full: production layout (212 pt). Compact: icons only (60 pt).
                Sidebar().frame(width: model.sidebarCompact ? Sidebar.compactWidth : Sidebar.fullWidth, alignment: .leading)
                    .clipped()
                VStack(spacing: 0) {
                    CriticalAlertBanner()
                    UpdateBanner()
                    SiteErrorBanner()
                    UpdatedBanner()
                    DemoBanner()
                    ConnectionBanner()
                    Group {
                        switch model.section {
                        case .overview: OverviewPage()
                        case .panels: PanelsPage()
                        case .history: HistoryPage()
                        case .alerts: AlertsPage()
                        case .gateway: GatewayPage()
                        case .settings: SettingsPage()
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                // Pages start below the toolbar; clip so scrolled content never slides under the
                // transparent title bar and its chips (the background still runs to the top edge).
                .clipped()
            }
        }
        .background(WindowChrome { visible in
            if model.windowVisible != visible { model.windowVisible = visible }
        })
        .background(WindowTransparency(clear: glass.active))
        .background {
            if glass.active {
                WindowMotionProbe { moving in if model.windowMoving != moving { model.windowMoving = moving } }
            }
        }
        .modifier(ClearWindowContainer(clear: glass.active))
        .modifier(MainWindowOpener())
        .navigationTitle("SunPulse")
        .toolbar {
            ToolbarItem(placement: .navigation) {
                // App icon; the window title next to it reads "SunPulse" (page titles live in the content).
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 20, height: 20)
            }
            ToolbarItem(placement: .primaryAction) {
                GlassGroup(spacing: 8) {
                    HStack(spacing: 8) {
                        StatusChip()
                        if !model.pvsHost.isEmpty {
                            Chip(text: "PVS6 · " + model.pvsHostShort, dot: nil, mono: true)
                        }
                    }
                }
                .fixedSize()
            }
            ToolbarItem(placement: .primaryAction) { AppearanceMenu() }
        }
        .toolbarBackground(.hidden, for: .windowToolbar)
        .sheet(isPresented: Binding(get: { model.needsOnboarding && !onboardingDismissed },
                                    set: { if !$0 { onboardingDismissed = true } })) {
            OnboardingView()
        }
        // Appearance is applied on the AppKit side only: SwiftUI's preferredColorScheme(nil) does not
        // hand a window back to the system appearance once it was forced, which broke 自动.
        .onAppear { appearance.applyToApp() }
        .onChange(of: appearance) { _, a in a.applyToApp() }
        .tint(T.home)
    }
}

/// Transparent, separator-less title bar with full-size content (set on the hosting NSWindow).
struct WindowChrome: NSViewRepresentable {
    /// Called with true when any part of the window is visible, false when minimised / hidden / covered.
    var onVisibility: (Bool) -> Void = { _ in }

    final class Probe: NSView {
        var onVisibility: (Bool) -> Void = { _ in }
        private var done = false
        private var token: NSObjectProtocol?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let w = window, !done else { return }
            done = true // configure once; re-setting window properties on every update loops SwiftUI
            guard MainWindow.adopt(w) else { return }
            w.styleMask.insert(.fullSizeContentView)
            w.titlebarAppearsTransparent = true
            w.titlebarSeparatorStyle = .none
            Self.fitOnScreen(w)
            token = NotificationCenter.default.addObserver(forName: NSWindow.didChangeOcclusionStateNotification,
                                                           object: w, queue: .main) { [weak self, weak w] _ in
                guard let w else { return }
                self?.onVisibility(w.occlusionState.contains(.visible))
            }
            onVisibility(w.occlusionState.contains(.visible))
        }
        deinit { if let token { NotificationCenter.default.removeObserver(token) } }

        /// A restored or default frame taller / wider than the visible screen hides the bottom of
        /// every page (it looks like the page cannot scroll). Shrink and move it inside.
        static func fitOnScreen(_ w: NSWindow) {
            guard let screen = w.screen ?? NSScreen.main else { return }
            let vis = screen.visibleFrame
            var f = w.frame
            f.size.width = min(f.width, vis.width)
            f.size.height = min(f.height, vis.height)
            f.origin.x = min(max(f.minX, vis.minX), vis.maxX - f.width)
            f.origin.y = min(max(f.minY, vis.minY), vis.maxY - f.height)
            if f != w.frame { w.setFrame(f, display: true) }
        }
    }
    func makeNSView(context: Context) -> NSView { let p = Probe(); p.onVisibility = onVisibility; return p }
    func updateNSView(_ v: NSView, context: Context) {}
}

/// Live / replay / offline status chip shown in the toolbar.
struct StatusChip: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        switch model.connection {
        case .online where model.isLive:
            // New power readings arrive at the slower of the gateway poll (20 s) and the app's refresh.
            Chip(text: String(format: L("status.liveEvery"), Int(max(model.refreshSeconds, model.site.settings.liveInterval))), dot: T.export, beat: model.windowVisible ? model.lastUpdate : nil)
        case .online:
            Chip(text: L("status.replay") + " · " + Clock.hm(model.replayTime ?? Date()),
                 dot: T.warn)
        case .connecting:
            Chip(text: L("status.connecting"), dot: T.idle)
        case .gatewayOffline:
            Chip(text: L("conn.short.offline"), dot: T.warn)
        default:
            Chip(text: L("status.daemonDown"), dot: T.alert)
        }
    }
}

struct Sidebar: View {
    static let fullWidth: CGFloat = 212
    static let compactWidth: CGFloat = 60
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        if model.sidebarCompact { compactBody } else { fullBody }
    }

    // MARK: Compact (icons only)

    var compactBody: some View {
        VStack(spacing: 2) {
            ForEach(NavSection.monitoring) { compactRow($0) }
            Divider().frame(width: 24).padding(.vertical, 8)
            ForEach(NavSection.system) { compactRow($0) }
            Spacer()
            toggleButton
            Circle().fill(statusDot).frame(width: 8, height: 8)
                .help(statusHelp)
                .padding(.top, 8).padding(.bottom, 4)
        }
        .padding(.top, 18)
        .padding(.horizontal, 8)
        .frame(width: Self.compactWidth)
    }

    func compactRow(_ s: NavSection) -> some View {
        let selected = model.section == s
        return Image(systemName: s.icon)
            .font(.system(size: 14))
            .foregroundStyle(selected ? T.home : T.text2)
            .frame(width: 40, height: 30)
            .background(RoundedRectangle(cornerRadius: 8).fill(selected ? T.home.opacity(0.16) : .clear))
            .overlay(alignment: .topTrailing) {
                if s == .alerts, model.unresolvedAlerts > 0 {
                    Circle().fill(T.warn).frame(width: 7, height: 7).offset(x: -6, y: 5)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture { model.section = s }
            .help(s == .alerts && model.unresolvedAlerts > 0 ? "\(s.title) (\(model.unresolvedAlerts))" : s.title)
            .accessibilityLabel(s.title)
            .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }

    var toggleButton: some View {
        Button {
            withAnimation(.easeInOut(duration: 0.22)) { model.sidebarCompact.toggle() }
        } label: {
            Image(systemName: model.sidebarCompact ? "sidebar.right" : "sidebar.left")
                .font(.system(size: 12)).foregroundStyle(T.text3)
                .frame(width: 28, height: 22).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help((model.sidebarCompact ? L("sidebar.expand") : L("sidebar.compact")) + "  ⌃⌘S")
    }

    var statusDot: Color {
        switch model.connection {
        case .online: model.isLive ? T.export : T.warn
        case .connecting: T.idle
        case .gatewayOffline: T.warn
        default: T.alert
        }
    }

    var statusHelp: String {
        "SunPulse \(AppVersion.display) · sunpulsed " + (model.status?.version ?? "—")
    }

    // MARK: Full (production layout)

    var fullBody: some View {
        VStack(alignment: .leading, spacing: 2) {
            group(L("nav.group.monitoring"), NavSection.monitoring)
            group(L("nav.group.system"), NavSection.system).padding(.top, 10)
            Spacer()
            footer
        }
        .padding(.horizontal, 10)
        .frame(width: Self.fullWidth)
    }

    func group(_ title: String, _ items: [NavSection]) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.system(size: 10, weight: .semibold)).tracking(1.2).foregroundStyle(T.text3)
                .padding(.horizontal, 8).padding(.bottom, 4)
            ForEach(items) { row($0) }
        }
    }

    func row(_ s: NavSection) -> some View {
        let selected = model.section == s
        return HStack(spacing: 9) {
            Image(systemName: s.icon).frame(width: 18)
                .foregroundStyle(selected ? T.home : T.text2)
            Text(s.title).foregroundStyle(T.text)
            Spacer()
            if s == .alerts, model.unresolvedAlerts > 0 {
                Text("\(model.unresolvedAlerts)").font(T.number(10, .bold))
                    .padding(.horizontal, 6).padding(.vertical, 1)
                    .background(Capsule().fill(T.warn)).foregroundStyle(.black.opacity(0.8))
            }
        }
        .font(.system(size: 13))
        .padding(.vertical, 6).padding(.horizontal, 8)
        .background(RoundedRectangle(cornerRadius: 8).fill(selected ? T.home.opacity(0.16) : .clear))
        .contentShape(Rectangle())
        .onTapGesture { model.section = s }
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }

    var footer: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(verbatim: "SunPulse \(AppVersion.display)")
            Text(verbatim: "sunpulsed " + (model.status?.version ?? "—"))
            Text(verbatim: "API :" + (URL(string: model.apiAddress)?.port.map(String.init) ?? "8787"))
            if let size = model.databaseSize {
                Text(verbatim: "DB " + ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
            }
        }
        .font(T.mono(10)).foregroundStyle(T.text3)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 8).padding(.bottom, 12)
        // The compact-mode toggle floats over the footer's corner, so the full layout is unchanged.
        .overlay(alignment: .bottomTrailing) { toggleButton.padding(.bottom, 10) }
    }
}

/// Dev / debug builds started with `-SunPulseScreenshotDemo YES`: the made-up demo site (its own
/// "SunPulse Demo" folder) without the demo / update banners, for README screenshots. Always off in
/// release builds, so the installed app can never hide the demo banner.
enum ScreenshotDemo {
    static var isOn: Bool {
        #if DEBUG || SUNPULSE_DEV
        UserDefaults.standard.bool(forKey: "SunPulseScreenshotDemo")
        #else
        false
        #endif
    }

    /// `-SunPulseCaptureTo /path.png`: the app draws its own main window into that PNG (2×, no
    /// metadata) after `-SunPulseCaptureDelay` seconds (default 12) and quits. Offscreen
    /// drawing cannot show the window-server glass, so the capture uses the opaque look.
    static var captureTo: String? {
        #if DEBUG || SUNPULSE_DEV
        isOn ? UserDefaults.standard.string(forKey: "SunPulseCaptureTo") : nil
        #else
        nil
        #endif
    }
    static var capturing: Bool { captureTo != nil }

    @MainActor static func captureIfRequested() {
        guard let out = captureTo else { return }
        let d = UserDefaults.standard
        let delay = d.double(forKey: "SunPulseCaptureDelay") > 0 ? d.double(forKey: "SunPulseCaptureDelay") : 12
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            guard let w = MainWindow.current else { return }
            let size = (d.string(forKey: "SunPulseCaptureSize") ?? "1280x800").split(separator: "x").compactMap { Double($0) }
            if size.count == 2 { w.setContentSize(NSSize(width: size[0], height: size[1])) }
        }
        // `-SunPulseCaptureScroll <points>`: scroll the page's tallest scroll view down first.
        if d.double(forKey: "SunPulseCaptureScroll") > 0 {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay - 1.5) {
                func all(_ v: NSView) -> [NSView] { [v] + v.subviews.flatMap(all) }
                guard let root = MainWindow.current?.contentView,
                      let sv = all(root).compactMap({ $0 as? NSScrollView })
                        .max(by: { ($0.documentView?.frame.height ?? 0) < ($1.documentView?.frame.height ?? 0) }) else { return }
                sv.contentView.scroll(to: NSPoint(x: 0, y: d.double(forKey: "SunPulseCaptureScroll")))
                sv.reflectScrolledClipView(sv.contentView)
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            if let w = MainWindow.current, let view = w.contentView?.superview ?? w.contentView,
               let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(view.bounds.width * 2),
                                          pixelsHigh: Int(view.bounds.height * 2), bitsPerSample: 8, samplesPerPixel: 4,
                                          hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) {
                rep.size = view.bounds.size // 2× pixels, as on a Retina display
                view.cacheDisplay(in: view.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out))
            }
            NSApp.terminate(nil)
        }
    }
}

/// Permanent orange strip whenever the numbers are not from the user's device.
struct DemoBanner: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        if model.isDemoData && !ScreenshotDemo.isOn {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                Text(L("demo.banner")).font(.system(size: 13, weight: .semibold))
                Spacer()
                Text(verbatim: model.apiAddress).font(T.mono(11))
            }
            .foregroundStyle(.black.opacity(0.85))
            .padding(.horizontal, 14).padding(.vertical, 8)
            .bannerBackground(Color.orange)
            .accessibilityElement(children: .combine)
        }
    }
}

/// Shown whenever data is not live: daemon stopped, no token, or gateway unreachable.
struct ConnectionBanner: View {
    @Environment(AppModel.self) private var model
    @Environment(ServiceController.self) private var service
    @State private var showDetails = false

    /// Daemon not reachable and the bundled service can be managed from here.
    private var serviceDown: Bool {
        (model.connection == .daemonStopped || model.connection == .noToken) && service.helperURL != nil
    }
    private var needsPassword: Bool { serviceDown && !service.hasPasswordFile }

    var body: some View {
        if let (title, detail, raw, color) = content {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: "exclamationmark.circle.fill").foregroundStyle(color)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.headline).foregroundStyle(T.text)
                    if let link = model.status?.link, !link.state.isEmpty, link.state != "online", model.connection == .gatewayOffline {
                        TimelineView(.periodic(from: .now, by: 1)) { ctx in
                            Text(LinkText.describe(link, now: ctx.date)).font(.callout.weight(.medium)).foregroundStyle(T.text)
                                .monospacedDigit()
                        }
                    }
                    Text(detail).font(.callout).foregroundStyle(T.text2)
                    if model.connection == .gatewayOffline, let last = model.status?.live.lastSuccess {
                        // The page keeps showing the last reading; make clear it is not live.
                        let d = Date(timeIntervalSince1970: TimeInterval(last))
                        TimelineView(.periodic(from: .now, by: 30)) { ctx in
                            Text(String(format: L("conn.lastData"), Clock.hms(d), max(0, Int(ctx.date.timeIntervalSince(d) / 60))))
                                .font(.callout).foregroundStyle(T.warn).monospacedDigit()
                        }
                    }
                    if let raw, !raw.isEmpty {
                        DisclosureGroup(L("conn.details"), isExpanded: $showDetails) {
                            Text(raw).font(T.mono(10)).foregroundStyle(T.text3).textSelection(.enabled)
                                .lineLimit(8).frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .font(.caption).foregroundStyle(T.text2)
                    }
                }
                Spacer()
                if needsPassword {
                    Button(L("service.enterPassword")) { model.focusPassword = true; model.section = .settings }
                        .nativeButton(prominent: true)
                } else if serviceDown {
                    Button(L("service.start")) {
                        Task { await service.start(); try? await Task.sleep(nanoseconds: 2_000_000_000); await model.refreshAll() }
                    }
                    .nativeButton(prominent: true).disabled(service.busy)
                }
                Button(L("action.retry")) { Task { await model.retryNow() } }.nativeButton()
            }
            .padding(12)
            .bannerBackground(color.opacity(0.12), glassTint: color.opacity(0.28), rule: color.opacity(0.35))
        }
    }

    var content: (String, String, String?, Color)? {
        if needsPassword { return (L("service.needPassword.title"), L("service.needPassword.detail"), nil, T.warn) }
        if serviceDown { return (L("conn.daemonStopped.title"), L("service.stopped.detail"), service.errorTail(), T.alert) }
        switch model.connection {
        case .online, .connecting: return nil
        case .daemonStopped: return (L("conn.daemonStopped.title"), L("conn.daemonStopped.detail"), nil, T.alert)
        case .noToken: return (L("conn.noToken.title"), L("conn.noToken.detail"), nil, T.warn)
        case .unauthorized: return (L("conn.unauthorized.title"), L("conn.unauthorized.detail"), nil, T.warn)
        case .gatewayOffline:
            return (L("conn.gatewayOffline.title"), Self.friendly(model.status?.live.lastError), model.status?.live.lastError, T.warn)
        }
    }

    /// Plain-language reading of the collector's last error; the raw text goes under "Details".
    static func friendly(_ raw: String?) -> String {
        guard let raw, !raw.isEmpty else { return L("conn.err.generic") }
        if raw.contains("0x0040") || raw.contains("status: 400") || raw.contains("status: 401") || raw.contains("status: 403") {
            return L("conn.err.rejected")
        }
        if raw.contains("Code=-1001") { return L("conn.err.timeout") }
        if ["Code=-1004", "Code=-1003", "Code=-1009", "Code=-1005"].contains(where: raw.contains) { return L("conn.err.unreachable") }
        if raw.contains("certificate") { return L("conn.err.certificate") }
        return L("conn.err.generic")
    }
}

/// Scrollable page body with standard padding and an optional header line.
struct Page<Content: View>: View {
    var header: String?
    @ViewBuilder var content: Content
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                PageHeader(subtitle: header)
                content
            }
            .padding(20)
            .padding(.bottom, 4) // 24 pt below the last card
            .frame(maxWidth: 1500, alignment: .leading)
            .frame(maxWidth: .infinity)
            .glassGroup(spacing: 0)
        }
        .scrollContentBackground(.hidden)
        .defaultScrollAnchor(Self.devAnchor)
    }

    /// Dev screenshots: `-SunPulsePageScroll bottom` opens pages scrolled to the end.
    private static var devAnchor: UnitPoint? {
        #if DEBUG || SUNPULSE_DEV
        UserDefaults.standard.string(forKey: "SunPulsePageScroll") == "bottom" ? .bottom : nil
        #else
        nil
        #endif
    }
}

/// Page title (22 pt semibold) with an optional mono subtitle — the first line of the content.
struct PageHeader: View {
    @Environment(AppModel.self) private var model
    var subtitle: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(model.section.title).font(.system(size: 22, weight: .semibold)).foregroundStyle(T.text)
            if let subtitle { Text(subtitle).font(T.mono(11)).foregroundStyle(T.text2) }
        }
        .padding(.bottom, 4)
    }
}

/// Mini stat card (Panels / History pages).
struct StatCard: View {
    var title: String
    var value: String
    var unit: String?
    var sub: String?
    var color: Color = T.text
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            CardTitle(text: title)
            BigNumber(value: value, unit: unit, size: 22, color: color)
            Text(sub ?? " ").font(T.mono(10)).foregroundStyle(T.text3).lineLimit(1)
        }
        .card(padding: 14)
    }
}

/// The probe state machine in words: "网关无响应 · 下次探测 1:42 后".
enum LinkText {
    static func describe(_ link: APIStatus.Link, now: Date) -> String {
        switch link.state {
        case "probing":
            guard let s = link.secondsToNext(now: now), s > 0 else { return L("link.probingNow") }
            return String(format: L("link.probing"), String(format: "%d:%02d", s / 60, s % 60))
        case "recovering":
            return String(format: L("link.recovering"), link.rounds ?? 0, 2)
        default: return L("gateway.polling.ok")
        }
    }

    /// Below the state: why it is slow on purpose.
    static func note(_ link: APIStatus.Link) -> String {
        String(format: L("link.note"), Int((link.cap ?? 180) / 60))
    }
}

/// A settings read or write failed: the previous state is kept and nothing is silently dropped.
struct SiteErrorBanner: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        if let e = model.siteError {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                Text(String(format: L("site.error"), e)).font(.system(size: 12, weight: .medium)).lineLimit(2)
                    .textSelection(.enabled)
                Spacer()
                Button(L("action.dismiss")) { model.site.lastError = nil; model.siteError = nil }
            }
            .foregroundStyle(.black.opacity(0.85))
            .padding(.horizontal, 14).padding(.vertical, 8)
            .bannerBackground(Color.orange)
        }
    }
}
