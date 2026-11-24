import Charts
import SwiftUI
import SunPulseClient
import SunPulseKit

// MARK: - History

struct HistoryPage: View {
    @Environment(AppModel.self) private var model
    @State private var period = "day"
    @State private var rows: [APIEnergy] = []
    @State private var grow = 0.0

    struct Bar: Identifiable {
        var id: String { period + series }
        var period: String, series: String, kWh: Double
    }

    var body: some View {
        let total = Self.sum(rows)
        // Self-sufficiency only over complete days (a day that starts at 20:01 has no PV and would
        // pull the ratio down); the table shows each day's own value, partial days flagged.
        let complete = rows.filter { !$0.isPartial }
        let ratioBase = complete.isEmpty ? total : Self.sum(complete)
        let partialCount = rows.count - complete.count
        Page(header: nil) {
            Picker("", selection: $period) {
                Text(L("history.day")).tag("day"); Text(L("history.month")).tag("month"); Text(L("history.year")).tag("year")
            }
            .pickerStyle(.segmented).labelsHidden().frame(width: 240)

            LazyVGrid(columns: [GridItem(.adaptive(minimum: 170), spacing: 12)], spacing: 12) {
                StatCard(title: L("history.total.solar"), value: total.pvKWh.fixed(1), unit: "kWh", color: T.solar)
                StatCard(title: L("history.total.home"), value: total.loadKWh.fixed(1), unit: "kWh", color: T.home)
                StatCard(title: L("history.total.imported"), value: total.importedKWh.fixed(1), unit: "kWh", color: T.importC)
                StatCard(title: L("history.total.exported"), value: total.exportedKWh.fixed(1), unit: "kWh",
                         sub: L("gauge.selfSufficiency") + " " + (EnergyRatios.selfSufficiency(ratioBase)?.percent ?? "—")
                            + (partialCount > 0 && !complete.isEmpty ? " " + L("history.completeDaysOnly") : ""), color: T.export)
            }
            if period == "day", partialCount > 0 {
                Text(String(format: L("history.partialNote"), partialCount)).font(.caption).foregroundStyle(T.text3)
            }

            VStack(alignment: .leading, spacing: 10) {
                CardTitle(text: L("history.chart"))
                if rows.isEmpty {
                    Text(L("chart.empty")).foregroundStyle(T.text3).frame(maxWidth: .infinity, minHeight: 240)
                } else {
                    Chart {
                        ForEach(bars) { b in
                            BarMark(x: .value(L("history.period"), b.period), y: .value("kWh", b.kWh * grow))
                                .position(by: .value(L("chart.series"), b.series))
                                .foregroundStyle(by: .value(L("chart.series"), b.series))
                                .cornerRadius(4)
                        }
                        ForEach(rows) { r in
                            LineMark(x: .value(L("history.period"), label(r.period)), y: .value("kWh", EnergyRatios.netGrid(r) * grow), series: .value("s", "net"))
                                .foregroundStyle(T.importC).lineStyle(StrokeStyle(lineWidth: 1.6, dash: [4, 3]))
                            PointMark(x: .value(L("history.period"), label(r.period)), y: .value("kWh", EnergyRatios.netGrid(r) * grow))
                                .foregroundStyle(T.importC).symbolSize(22)
                        }
                    }
                    .chartForegroundStyleScale([L("series.solar"): T.solar, L("series.home"): T.home, L("history.total.exported"): T.export])
                    .chartYAxis { AxisMarks { _ in AxisGridLine().foregroundStyle(T.stroke); AxisValueLabel().foregroundStyle(T.text3) } }
                    .chartXAxis { AxisMarks { _ in AxisValueLabel().foregroundStyle(T.text3) } }
                    .chartLegend(position: .bottom, alignment: .leading)
                    .frame(height: 260)
                    Text(L("history.netLine")).font(.system(size: 10)).foregroundStyle(T.text3)
                }
            }
            .card()

            VStack(alignment: .leading, spacing: 8) {
                CardTitle(text: L("history.table"))
                Grid(alignment: .trailing, horizontalSpacing: 18, verticalSpacing: 6) {
                    GridRow {
                        ForEach([L("history.period"), L("series.solar"), L("series.home"), L("history.total.imported"),
                                 L("history.total.exported"), L("balance.net"), L("gauge.selfSufficiency")], id: \.self) {
                            Text($0).font(.system(size: 10, weight: .semibold)).foregroundStyle(T.text3)
                        }
                    }
                    Divider().overlay(T.stroke).gridCellUnsizedAxes(.horizontal)
                    ForEach(rows.reversed()) { r in
                        GridRow {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(r.period)
                                if r.isPartial, let from = r.dataFrom {
                                    Text(String(format: L("history.partialFrom"), Clock.hm(Date(timeIntervalSince1970: TimeInterval(from)))))
                                        .font(.system(size: 9)).foregroundStyle(T.warn)
                                } else if r.isPartial {
                                    Text(L("history.partial")).font(.system(size: 9)).foregroundStyle(T.warn)
                                }
                                if let g = r.gapMinutes, g >= 15 {
                                    Text(String(format: L("history.gapMinutes"), g)).font(.system(size: 9)).foregroundStyle(T.text3)
                                }
                            }
                            .gridColumnAlignment(.leading)
                            Text(r.pvKWh.fixed(1)); Text(r.loadKWh.fixed(1)); Text(r.importedKWh.fixed(1)); Text(r.exportedKWh.fixed(1))
                            Text(EnergyRatios.netGrid(r).signedFixed1).foregroundStyle(EnergyRatios.netGrid(r) > 0 ? T.importC : T.export)
                            Text(EnergyRatios.selfSufficiency(r).map { $0.percent + (r.isPartial ? "*" : "") } ?? "—")
                                .foregroundStyle(r.isPartial ? T.text3 : T.text)
                        }
                        .font(T.mono(11)).foregroundStyle(T.text)
                    }
                }
            }
            .card()
        }
        .task(id: period) {
            rows = await model.history(period)
            grow = 0
            withAnimation(.spring(duration: 0.7)) { grow = 1 }
        }
    }

    static func sum(_ rows: [APIEnergy]) -> APIEnergy {
        rows.reduce(APIEnergy(period: "", pvKWh: 0, importedKWh: 0, exportedKWh: 0, loadKWh: 0)) {
            APIEnergy(period: "", pvKWh: $0.pvKWh + $1.pvKWh, importedKWh: $0.importedKWh + $1.importedKWh,
                      exportedKWh: $0.exportedKWh + $1.exportedKWh, loadKWh: $0.loadKWh + $1.loadKWh)
        }
    }

    var bars: [Bar] {
        rows.flatMap { r in
            [Bar(period: label(r.period), series: L("series.solar"), kWh: r.pvKWh),
             Bar(period: label(r.period), series: L("series.home"), kWh: r.loadKWh),
             Bar(period: label(r.period), series: L("history.total.exported"), kWh: r.exportedKWh)]
        }
    }

    /// Short axis label: "11-22" for days, "2026-11" for months, the year for years.
    func label(_ p: String) -> String { period == "day" && p.count == 10 ? String(p.dropFirst(5)) : p }
}

// MARK: - Alerts

struct AlertsPage: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let open = model.alerts.filter { $0.resolvedAt == nil }
        let resolved = model.alerts.filter { $0.resolvedAt != nil }
        Page(header: nil) {
            if model.alerts.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "checkmark.seal.fill").font(.system(size: 30)).foregroundStyle(T.export)
                    Text(L("alerts.empty")).foregroundStyle(T.text2)
                }
                .frame(maxWidth: .infinity, minHeight: 240).card()
            }
            if !open.isEmpty { group(L("alerts.open") + " · \(open.count)", open) }
            if !resolved.isEmpty { group(L("alerts.resolved") + " · \(resolved.count)", resolved).opacity(0.6) }
        }
    }

    func group(_ title: String, _ items: [APIAlert]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            CardTitle(text: title)
            ForEach(items) { a in
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: icon(a.level)).font(.system(size: 18, weight: .semibold)).foregroundStyle(color(a.level))
                        .frame(width: 30, height: 30).background(RoundedRectangle(cornerRadius: 8).fill(color(a.level).opacity(0.15)))
                    VStack(alignment: .leading, spacing: 3) {
                        Text(model.alertMessage(a)).font(.system(size: 13, weight: .medium)).foregroundStyle(T.text)
                        Text(a.code + (a.params.isEmpty ? "" : "  " + a.params.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " ")))
                            .font(T.mono(10)).foregroundStyle(T.text3).textSelection(.enabled)
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 3) {
                        Text(Date(timeIntervalSince1970: TimeInterval(a.raisedAt)).formatted(date: .abbreviated, time: .shortened))
                        if let r = a.resolvedAt {
                            Text(L("alerts.resolved") + " " + Date(timeIntervalSince1970: TimeInterval(r)).formatted(date: .omitted, time: .shortened))
                        }
                    }
                    .font(T.mono(10)).foregroundStyle(T.text2)
                }
                if a.id != items.last?.id { Divider().overlay(T.stroke) }
            }
        }
        .card()
    }

    func icon(_ level: String) -> String {
        level == "critical" ? "xmark.octagon.fill" : level == "warning" ? "exclamationmark.triangle.fill" : "info.circle.fill"
    }
    func color(_ level: String) -> Color { level == "critical" ? T.alert : level == "warning" ? T.warn : T.home }
}

// MARK: - Gateway & meters

struct GatewayPage: View {
    @Environment(AppModel.self) private var model
    static let spacing: CGFloat = 14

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
                    note: L("gateway.clock.note")) {
                    clockFigure
                } footer: {
                    Sparkline(values: model.latencyHistory, color: T.home).frame(height: 30)
                }
            }
            if model.meters.isEmpty {
                Text(L("chart.empty")).foregroundStyle(T.text3).card()
            } else {
                EqualRow { ForEach(model.meters) { MeterCard(meter: $0) } }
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

    /// Polling health: all three polls answering, or how many consecutive failures.
    var pollingHealth: String? {
        guard let st = model.status else { return nil }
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
                LabeledContent(L("settings.apiAddress"), value: model.apiAddress).font(T.mono(12))
            }
            ServiceSettingsSection()
            MenuBarSettingsSection()
            LocationSettingsSection()
            Section(L("settings.display")) {
                Picker(L("settings.refresh"), selection: $model.refreshSeconds) {
                    ForEach([5.0, 10, 30, 60], id: \.self) { Text("\(Int($0)) s").tag($0) }
                }
                .pickerStyle(.segmented)
                Picker(L("appearance.title"), selection: $appearance) {
                    ForEach(Appearance.allCases) { Label($0.title, systemImage: $0.symbol).tag($0) }
                }
                .pickerStyle(.segmented)
                Picker(L("settings.language"), selection: $language) {
                    ForEach(AppLanguage.allCases) { Text($0.label).tag($0) }
                }
                .onChange(of: language) { _, v in v.apply() }
                if language != launchLanguage {
                    Text(L("settings.language.restart")).font(.caption).foregroundStyle(T.text3)
                }
                Toggle(L("settings.launchAtLogin"), isOn: $loginItem)
                    .onChange(of: loginItem) { _, v in model.launchAtLogin = v }
            }
            Section(L("settings.panels")) {
                HStack {
                    Text(L("settings.panelLow"))
                    Slider(value: $model.panelLowPercent, in: 10...80, step: 5)
                    Text("\(Int(model.panelLowPercent))%").font(T.mono(12)).frame(width: 40)
                }
                Text(L("settings.panelLow.note")).font(.caption).foregroundStyle(T.text3)
            }
            PanelGroupsSection()
            Section(L("settings.about")) {
                LabeledContent(L("settings.appVersion"), value: AppVersion.display)
                UpdateSettingsRows()
                LabeledContent(L("settings.daemonVersion"), value: model.status?.version ?? L("settings.daemonVersion.unknown"))
                if model.status != nil, model.status?.version == nil {
                    Text(L("settings.daemonVersion.old")).font(.caption).foregroundStyle(T.warn)
                } else if let v = model.status?.version, v != AppVersion.version {
                    Text(L("settings.versionMismatch")).font(.caption).foregroundStyle(T.warn)
                }
                LabeledContent(L("settings.license"), value: "MIT · © 2026 eliliu911")
                WhatsNewRows().id("whatsNew")
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .contentMargins(.bottom, 24, for: .scrollContent)
        .frame(maxWidth: 720)
        .frame(maxWidth: .infinity)
        .onAppear {
            loginItem = model.launchAtLogin
            if model.scrollToAbout { scrollToAbout(proxy) }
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
