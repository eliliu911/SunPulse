import Charts
import SwiftUI
import SunPulseClient
import SunPulseKit

// MARK: - Gateway & meters

struct GatewayPage: View {
    @Environment(AppModel.self) private var model
    static let spacing: CGFloat = 14
    /// Ticks once a second while the gateway is being probed (the countdown).
    @State private var now = Date()
    private var probing: Bool { (model.status?.link?.state ?? "online") != "online" }

    var body: some View {
        let gw = model.gateway
        Page(header: nil) {
            // One grid: three equal columns of equal height on top; the meters below in two equal
            // columns with the same outer edges (each 1.5 of the top columns).
            EqualRow {
                GatewayCard(title: L("gateway.pvs"), lines: [
                    (L("gateway.model"), gw?.model), (L("gateway.serial"), gw?.serialMasked),
                    (L("gateway.firmware"), gw?.softwareVersion), (L("gateway.hardware"), gw?.hardwareVersion),
                    (L("gateway.uptime"), gw?.uptimeSeconds.map(uptime)), (L("gateway.ram"), gw?.ramPercent.map { ($0 / 100).percent })]) {
                    ringFigure(fraction: (gw?.cpuPercent ?? 0) / 100, value: gw?.cpuPercent.map { ($0 / 100).percent } ?? "—",
                               color: T.home, caption: L("gateway.cpu"))
                }
                GatewayCard(title: L("gateway.flashWear"), lines: [
                    (L("gateway.threshold"), "80%"), (L("gateway.flash"), gw?.flashPercent.map { ($0 / 100).percent }),
                    (L("gateway.session"), sessionState), (L("gateway.lastContact"), lastContact),
                    (L("gateway.polling"), pollingHealth)]) {
                    ringFigure(fraction: (gw?.flashWearPercent ?? 0) / 100, value: gw?.flashWearPercent.map { ($0 / 100).percent } ?? "—",
                               color: (gw?.flashWearPercent ?? 0) >= 80 ? T.alert : T.export, threshold: 0.8)
                }
                GatewayCard(title: L("gateway.clock"), lines: [
                    (L("gateway.latency"), model.latencyHistory.last.map { "\(Int($0)) ms" })],
                    note: clockNote) {
                    clockFigure
                } footer: {
                    Sparkline(values: model.latencyHistory, color: T.home).frame(height: 30)
                }
            }
            if probing, let link = model.status?.link {
                HStack(spacing: 8) {
                    Image(systemName: link.recovering ? "arrow.triangle.2.circlepath" : "antenna.radiowaves.left.and.right.slash")
                        .foregroundStyle(T.warn)
                    Text(LinkText.describe(link, now: now)).font(.callout.weight(.medium)).monospacedDigit()
                    Text(LinkText.note(link)).font(.caption).foregroundStyle(T.text3)
                    Spacer(minLength: 0)
                }
                .card()
            }
            GatewayHealthCard(rows: model.gatewayHealth)
            if model.meters.isEmpty {
                Text(L("chart.empty")).foregroundStyle(T.text3).card()
            } else {
                EqualRow { ForEach(model.meters) { MeterCard(meter: $0) } }
            }
        }
        .task(id: probing) {
            while probing && !Task.isCancelled {
                now = Date()
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
    }

    var sessionState: String {
        switch model.connection {
        case .online: L("gateway.session.ok")
        case .gatewayOffline: L("gateway.session.failing")
        default: "—"
        }
    }

    /// Last successful read of live data, devices and gateway info (local time).
    var lastContact: String? {
        guard let st = model.status else { return nil }
        let last = [st.live.lastSuccess, st.devices.lastSuccess, st.gateway.lastSuccess].compactMap { $0 }.max()
        return last.map { Clock.hms(Date(timeIntervalSince1970: TimeInterval($0))) }
    }

    /// Polling health: all three polls answering, how many consecutive failures, or the probe state.
    var pollingHealth: String? {
        guard let st = model.status else { return nil }
        if let link = st.link, link.state != "online" { return LinkText.describe(link, now: now) }
        let failures = max(st.live.consecutiveFailures, st.devices.consecutiveFailures, st.gateway.consecutiveFailures)
        return failures == 0 ? L("gateway.polling.ok") : String(format: L("gateway.polling.failing"), failures)
    }

    func ringFigure(fraction: Double, value: String, color: Color, threshold: Double? = nil, caption: String? = nil) -> some View {
        ZStack {
            Ring(fraction: fraction, color: color, lineWidth: 10)
            if let threshold {
                Rectangle().fill(T.warn).frame(width: 2, height: 14).offset(y: -39)
                    .rotationEffect(.degrees(360 * threshold))
            }
            VStack(spacing: 0) {
                Text(value).font(T.number(18))
                if let caption { Text(caption).font(.system(size: 9, weight: .medium)).foregroundStyle(T.text3) }
            }
        }
    }

    /// Same 92 pt figure slot as the rings: the offset as the big value.
    /// Only say the clocks disagree when they do (30 s or more); readings are stored with Mac time.
    var clockNote: String? {
        guard let off = model.live?.clockOffset else { return nil }
        return abs(off) >= 30 ? L("gateway.clock.note") : L("gateway.clock.ok")
    }

    var clockFigure: some View {
        let off = model.live?.clockOffset
        return VStack(spacing: 2) {
            Text(off.map(offset) ?? "—")
                .font(T.mono(17, .semibold)).foregroundStyle(abs(off ?? 0) > 120 ? T.warn : T.text)
                .lineLimit(1).minimumScaleFactor(0.6)
            Text(L("gateway.clock.vsMac")).font(.system(size: 10)).foregroundStyle(T.text3)
        }
    }

    func offset(_ s: Int64) -> String {
        let a = abs(s)
        return (s < 0 ? "−" : "+") + String(format: "%d:%02d:%02d", a / 3600, (a % 3600) / 60, a % 60)
    }

    func uptime(_ s: Double) -> String {
        let d = Int(s) / 86_400, h = (Int(s) % 86_400) / 3600, m = (Int(s) % 3600) / 60
        return d > 0 ? "\(d)d \(h)h" : "\(h)h \(m)m"
    }
}

/// Hourly health record of the last 7 days: CPU, memory and flash use as lines, restarts as
/// dashed rules, latest values beside the chart. For finding what the gateway looked like before
/// it hung or restarted.
struct GatewayHealthCard: View {
    var rows: [APIGatewayHealth]

    private struct Point: Identifiable {
        var id: String { series + String(date.timeIntervalSince1970) }
        var date: Date; var value: Double; var series: String
    }

    var body: some View {
        let latest = rows.last
        let restarts = APIGatewayHealth.restarts(rows)
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                CardTitle(text: L("gateway.health.title"))
                Spacer()
                Text(L("gateway.health.note")).font(.caption).foregroundStyle(T.text3)
            }
            if rows.isEmpty {
                Text(L("chart.empty")).foregroundStyle(T.text3)
            } else {
                HStack(alignment: .top, spacing: 18) {
                    chart(restarts: restarts).frame(height: 120).frame(maxWidth: .infinity)
                    Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 5) {
                        row(L("gateway.health.recorded"), latest.map { $0.date.formatted(.site.month(.defaultDigits).day().hour().minute()) })
                        row(L("gateway.uptime"), latest?.uptimeSeconds.map(Self.uptime))
                        row(L("gateway.cpu"), latest?.cpuPercent.map(Self.pct))
                        row(L("gateway.ram"), latest?.ramPercent.map(Self.pct))
                        row(L("gateway.flash"), latest?.flashPercent.map(Self.pct))
                        row(L("gateway.flashWear"), latest?.flashWearPercent.map(Self.pct))
                        row(L("gateway.health.restarts"), String(restarts.count))
                    }
                    .frame(width: 190, alignment: .leading)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }

    private func chart(restarts: [APIGatewayHealth]) -> some View {
        let cpu = L("gateway.cpu"), ram = L("gateway.ram"), flash = L("gateway.flash")
        let points = rows.flatMap { r in
            [(cpu, r.cpuPercent), (ram, r.ramPercent), (flash, r.flashPercent)].compactMap { s, v in
                v.map { Point(date: r.date, value: $0, series: s) }
            }
        }
        return Chart {
            ForEach(points) { p in
                LineMark(x: .value("t", p.date), y: .value("%", p.value))
                    .foregroundStyle(by: .value("s", p.series))
                    .interpolationMethod(.monotone)
                    .lineStyle(StrokeStyle(lineWidth: 1.4))
            }
            ForEach(restarts) { r in
                RuleMark(x: .value("t", r.date))
                    .foregroundStyle(T.warn.opacity(0.7))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
            }
        }
        .chartForegroundStyleScale([cpu: T.home, ram: T.solar, flash: T.export])
        .chartYScale(domain: 0...100)
        .chartYAxis {
            AxisMarks(values: [0, 50, 100]) { v in
                AxisGridLine()
                AxisValueLabel { Text(verbatim: "\(v.as(Int.self) ?? 0)%").font(.system(size: 9)) }
            }
        }
        .chartXAxis { AxisMarks(values: .stride(by: .day)) { AxisGridLine(); AxisValueLabel(format: .dateTime.weekday(.abbreviated)) } }
        .chartLegend(position: .top, alignment: .leading, spacing: 4)
    }

    @ViewBuilder private func row(_ label: String, _ value: String?) -> some View {
        GridRow(alignment: .firstTextBaseline) {
            Text(label).font(.system(size: 11)).foregroundStyle(T.text2).fixedSize()
            Text(value ?? "—").font(T.mono(11)).foregroundStyle(T.text).lineLimit(1)
        }
    }

    static func pct(_ v: Double) -> String { (v / 100).percent }
    static func uptime(_ s: Double) -> String {
        let d = Int(s) / 86_400, h = (Int(s) % 86_400) / 3600, m = (Int(s) % 3600) / 60
        return d > 0 ? "\(d)d \(h)h" : "\(h)h \(m)m"
    }
}

/// Children side by side in equal-width columns, all as tall as the tallest.
struct EqualRow<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        HStack(alignment: .top, spacing: GatewayPage.spacing) { content }
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// Gateway card: title, a 92 pt figure on the left, label / value rows on the right; values wrap
/// instead of truncating (full text also in the tooltip).
struct GatewayCard<Figure: View, Footer: View>: View {
    var title: String
    var lines: [(String, String?)]
    var note: String? = nil
    @ViewBuilder var figure: Figure
    @ViewBuilder var footer: Footer

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            CardTitle(text: title)
            // Figure beside the details when the column is wide enough, above them when not.
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .center, spacing: 14) {
                    figure.frame(width: 92, height: 92)
                    details(valueMinWidth: 120)
                }
                VStack(alignment: .leading, spacing: 12) {
                    figure.frame(width: 92, height: 92).frame(maxWidth: .infinity)
                    details(valueMinWidth: 0)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .card()
    }

    private func details(valueMinWidth: CGFloat) -> some View {
                VStack(alignment: .leading, spacing: 8) {
                    Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 6) {
                        ForEach(lines, id: \.0) { l in
                            GridRow(alignment: .firstTextBaseline) {
                                Text(l.0).font(.system(size: 11)).foregroundStyle(T.text2).fixedSize()
                                // One line (equal card heights); shrinks a little, then elides the
                                // middle; the full value is in the tooltip and can be selected.
                                Text(l.1 ?? "—").font(T.mono(11)).foregroundStyle(T.text)
                                    .lineLimit(1).minimumScaleFactor(0.75).truncationMode(.middle)
                                    .frame(minWidth: valueMinWidth, alignment: .leading)
                                    .help(l.1 ?? "")
                                    .textSelection(.enabled)
                            }
                        }
                    }
                    if let note {
                        Text(note).font(.system(size: 11)).foregroundStyle(T.text2).fixedSize(horizontal: false, vertical: true)
                    }
                    footer
                }
                .frame(maxWidth: .infinity, alignment: .leading)
    }
}

extension GatewayCard where Footer == EmptyView {
    init(title: String, lines: [(String, String?)], note: String? = nil, @ViewBuilder figure: () -> Figure) {
        self.init(title: title, lines: lines, note: note, figure: figure, footer: { EmptyView() })
    }
}

struct MeterCard: View {
    var meter: APIMeter
    var body: some View {
        let isProd = meter.kind == "production"
        let color = isProd ? T.solar : T.importC
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                CardTitle(text: isProd ? L("meter.production") : meter.kind == "consumption" ? L("meter.consumption") : L("meter.unknown"))
                if let ct = meter.ctScaleFactor {
                    Text(String(format: L("meter.ct"), ct.fixed(0))).font(T.mono(10)).foregroundStyle(T.text2)
                        .padding(.horizontal, 5).padding(.vertical, 1)
                        .background(Capsule().fill(T.track.opacity(0.6)))
                        .help(L("meter.ct.help"))
                }
                Spacer()
                Text("…" + meter.serial.suffix(4)).font(T.mono(10)).foregroundStyle(T.text3)
                    .help(meter.model ?? "")
            }
            // Primary row: real, apparent and reactive power, power factor.
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 16) {
                    BigNumber(value: meter.totalKW.fixed(3), unit: "kW", size: 26, color: color)
                    Spacer(minLength: 0)
                    figures
                }
                VStack(alignment: .leading, spacing: 8) {
                    BigNumber(value: meter.totalKW.fixed(3), unit: "kW", size: 26, color: color)
                    figures
                }
            }
            // Per phase: L1 | L2.
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 6) {
                GridRow {
                    Text("")
                    Text("L1").font(T.mono(10, .semibold)).foregroundStyle(T.text3)
                    Text("L2").font(T.mono(10, .semibold)).foregroundStyle(T.text3)
                }
                phaseRow(L("meter.phase.kw"), meter.l1KW, meter.l2KW, 3, "kW")
                phaseRow(L("meter.phase.vn"), meter.l1nVolts, meter.l2nVolts, 1, "V")
                phaseRow(L("meter.phase.a"), meter.l1Amps, meter.l2Amps, 2, "A")
                Divider().overlay(T.stroke).gridCellUnsizedAxes(.horizontal)
                row(L("meter.voltage"), meter.l12Volts.map { $0.fixed(1) + " V" })
                row(L("meter.frequency"), meter.frequencyHz.map { $0.fixed(2) + " Hz" })
                Divider().overlay(T.stroke).gridCellUnsizedAxes(.horizontal)
                row(L("meter.imported"), meter.importedKWh.map { $0.fixed(2) + " kWh" })
                row(L("meter.exported"), meter.exportedKWh.map { $0.fixed(2) + " kWh" })
                row(L("meter.net"), meter.netKWh.map { $0.fixed(2) + " kWh" })
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .card()
    }

    private var figures: some View {
        HStack(alignment: .firstTextBaseline, spacing: 16) {
            figure(L("meter.apparent"), meter.apparentKVA.map { $0.fixed(3) }, "kVA")
            figure(L("meter.reactive"), meter.reactiveKVar.map { $0.fixed(3) }, "kvar")
            figure(L("meter.pf"), meter.powerFactor.map { $0.fixed(3) }, nil)
        }
        .fixedSize()
    }

    func figure(_ title: String, _ value: String?, _ unit: String?) -> some View {
        VStack(alignment: .trailing, spacing: 2) {
            Text(title).font(.system(size: 10)).foregroundStyle(T.text3)
            Text((value ?? "—") + (unit.map { " " + $0 } ?? "")).font(T.mono(12, .medium)).foregroundStyle(T.text)
        }
        .lineLimit(1)
    }

    func phaseRow(_ k: String, _ a: Double?, _ b: Double?, _ d: Int, _ u: String) -> some View {
        GridRow {
            Text(k).font(.system(size: 11)).foregroundStyle(T.text2)
            Text(a.map { $0.fixed(d) + " " + u } ?? "—").font(T.mono(11)).foregroundStyle(T.text)
            Text(b.map { $0.fixed(d) + " " + u } ?? "—").font(T.mono(11)).foregroundStyle(T.text)
        }
    }

    func row(_ k: String, _ v: String?) -> some View {
        GridRow {
            Text(k).font(.system(size: 11)).foregroundStyle(T.text2)
            Text(v ?? "—").font(T.mono(11)).foregroundStyle(T.text).gridCellColumns(2)
        }
    }
}

// MARK: - Settings

struct SettingsPage: View {
    @Environment(AppModel.self) private var model
    @AppStorage(Appearance.storageKey) private var appearance: Appearance = .system
    @State private var language = AppLanguage.current
    private let launchLanguage = AppLanguage.current
    @State private var loginItem = false

    var body: some View {
        @Bindable var model = model
        ScrollViewReader { proxy in
        Form {
            Section { } header: { PageHeader(subtitle: nil) }
            DeviceSettingsSection()
            Section(L("settings.connection")) {
                LabeledContent(L("settings.apiAddress"), value: model.apiAddress).monospacedDigit()
            }
            ServiceSettingsSection()
            MenuBarSettingsSection()
            AlertSettingsSection()
            LocationSettingsSection()
            Section(L("settings.display")) {
                Picker(L("settings.refresh"), selection: $model.refreshSeconds) {
                    ForEach([5.0, 10, 30, 60], id: \.self) { Text("\(Int($0)) s").tag($0) }
                }
                .pickerStyle(.segmented)
                .formRow(L("settings.refresh"))
                Picker(L("appearance.title"), selection: $appearance) {
                    ForEach(Appearance.allCases) { Label($0.title, systemImage: $0.symbol).tag($0) }
                }
                .pickerStyle(.segmented)
                .formRow(L("appearance.title"))
                Picker(L("settings.language"), selection: $language) {
                    ForEach(AppLanguage.allCases) { Text($0.label).tag($0) }
                }
                .borderlessMenu().formRow(L("settings.language"))
                .onChange(of: language) { _, v in v.apply() }
                if language != launchLanguage {
                    Text(L("settings.language.restart")).font(.caption).foregroundStyle(T.text3)
                }
                Toggle(L("settings.launchAtLogin"), isOn: $loginItem)
                    .onChange(of: loginItem) { _, v in model.launchAtLogin = v }
            }
            Section(L("settings.panels")) {
                LabeledContent(L("settings.hotspot")) {
                    HStack {
                        Slider(value: $model.hotspotDeltaC, in: 2...30, step: 1).labelsHidden().frame(width: 220)
                        Text("\(Int(model.hotspotDeltaC)) °C").monospacedDigit().frame(width: 48, alignment: .trailing)
                    }
                }
                Text(L("settings.hotspot.note")).font(.caption).foregroundStyle(T.text3)
            }
            PanelGroupsSection()
            Section(L("settings.about")) {
                LabeledContent(L("settings.appVersion"), value: AppVersion.display)
                UpdateSettingsRows()
                LabeledContent(L("settings.daemonVersion"), value: model.status.flatMap { s in s.version.map { v in s.build.map { "\(v) (\($0))" } ?? v } } ?? L("settings.daemonVersion.unknown"))
                if model.status != nil, model.status?.version == nil {
                    Text(L("settings.daemonVersion.old")).font(.caption).foregroundStyle(T.warn)
                } else if let v = model.status?.version, v != AppVersion.version {
                    Text(L("settings.versionMismatch")).font(.caption).foregroundStyle(T.warn)
                }
                LabeledContent(L("settings.license"), value: "MIT · © 2026 eliliu911")
                WhatsNewRows().scrollAnchor("whatsNew")
            }
        }
        .sunPulseForm()
        .frame(maxWidth: 1500)
        .frame(maxWidth: .infinity)
        .onAppear {
            loginItem = model.launchAtLogin
            if model.scrollToAbout { scrollToAbout(proxy) }
            #if DEBUG || SUNPULSE_DEV
            // Dev screenshots: `-SunPulseSettingsScroll alerts` opens Settings at the alert sections.
            if let anchor = UserDefaults.standard.string(forKey: "SunPulseSettingsScroll") {
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 600_000_000)
                    proxy.scrollTo(anchor, anchor: .top)
                }
            }
            #endif
        }
        .onChange(of: model.scrollToAbout) { _, v in if v { scrollToAbout(proxy) } }
        }
    }

    private func scrollToAbout(_ proxy: ScrollViewProxy) {
        model.scrollToAbout = false
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 200_000_000)
            withAnimation { proxy.scrollTo("whatsNew", anchor: .top) }
        }
    }
}
