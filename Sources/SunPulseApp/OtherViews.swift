import Charts
import SwiftUI
import SunPulseClient

struct PanelsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if model.inverters.isEmpty {
            ContentUnavailableView(L("panels.empty"), systemImage: "moon.stars", description: Text(L("panels.empty.detail")))
        } else {
            Table(model.inverters) {
                TableColumn(L("panels.serial")) { Text("…" + $0.serial.suffix(4)).monospaced() }
                TableColumn(L("panels.ac")) { Text($0.acKW.kW).monospacedDigit() }
                TableColumn(L("panels.dc")) { Text($0.dcKW?.kW ?? "—").monospacedDigit() }
                TableColumn(L("panels.temp")) { i in Text(i.heatsinkC.map { $0.formatted(.number.precision(.fractionLength(0))) + " °C" } ?? "—") }
                TableColumn(L("panels.lifetime")) { Text($0.lifetimeKWh?.kWh ?? "—").monospacedDigit() }
            }
        }
    }
}

struct HistoryView: View {
    @Environment(AppModel.self) private var model
    @State private var period = "day"
    @State private var rows: [APIEnergy] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Picker(L("history.period"), selection: $period) {
                Text(L("history.day")).tag("day")
                Text(L("history.month")).tag("month")
                Text(L("history.year")).tag("year")
            }
            .pickerStyle(.segmented).frame(maxWidth: 320)
            if rows.isEmpty {
                ContentUnavailableView(L("chart.empty"), systemImage: "chart.bar")
            } else {
                Chart {
                    ForEach(rows) { r in
                        BarMark(x: .value(L("history.period"), r.period), y: .value("kWh", r.pvKWh))
                            .foregroundStyle(by: .value(L("chart.series"), L("series.solar")))
                            .position(by: .value(L("chart.series"), L("series.solar")))
                        BarMark(x: .value(L("history.period"), r.period), y: .value("kWh", r.importedKWh))
                            .foregroundStyle(by: .value(L("chart.series"), L("balance.imported")))
                            .position(by: .value(L("chart.series"), L("balance.imported")))
                        BarMark(x: .value(L("history.period"), r.period), y: .value("kWh", r.exportedKWh))
                            .foregroundStyle(by: .value(L("chart.series"), L("balance.exported")))
                            .position(by: .value(L("chart.series"), L("balance.exported")))
                    }
                }
                .chartForegroundStyleScale([L("series.solar"): Palette.solar, L("balance.imported"): Palette.grid,
                                            L("balance.exported"): Palette.export])
                .chartYAxisLabel("kWh")
                Table(rows.reversed()) {
                    TableColumn(L("history.period"), value: \.period)
                    TableColumn(L("series.solar")) { Text($0.pvKWh.kWh).monospacedDigit() }
                    TableColumn(L("series.home")) { Text($0.loadKWh.kWh).monospacedDigit() }
                    TableColumn(L("balance.imported")) { Text($0.importedKWh.kWh).monospacedDigit() }
                    TableColumn(L("balance.exported")) { Text($0.exportedKWh.kWh).monospacedDigit() }
                }
                .frame(minHeight: 160)
            }
        }
        .padding(20)
        .task(id: period) { rows = await model.history(period) }
    }
}

struct AlertsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if model.alerts.isEmpty {
            ContentUnavailableView(L("alerts.empty"), systemImage: "checkmark.seal")
        } else {
            List(model.alerts) { a in
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: icon(a.level)).foregroundStyle(color(a.level))
                    VStack(alignment: .leading, spacing: 3) {
                        Text(model.alertMessage(a))
                        HStack(spacing: 6) {
                            Text(Date(timeIntervalSince1970: TimeInterval(a.raisedAt)), format: .dateTime)
                            if let r = a.resolvedAt {
                                Text("·"); Text(L("alerts.resolved"))
                                Text(Date(timeIntervalSince1970: TimeInterval(r)), format: .dateTime.hour().minute())
                            } else {
                                Text("·"); Text(L("alerts.open")).foregroundStyle(color(a.level))
                            }
                        }
                        .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 4)
            }
        }
    }

    func icon(_ level: String) -> String {
        level == "critical" ? "xmark.octagon.fill" : level == "warning" ? "exclamationmark.triangle.fill" : "info.circle.fill"
    }
    func color(_ level: String) -> Color { level == "critical" ? .red : level == "warning" ? .orange : .blue }
}

struct GatewayView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                Card(title: L("gateway.title")) {
                    if let g = model.gateway {
                        Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 6) {
                            row(L("gateway.model"), g.model)
                            row(L("gateway.firmware"), g.softwareVersion)
                            row(L("gateway.hardware"), g.hardwareVersion)
                            row(L("gateway.uptime"), g.uptimeSeconds.map {
                                Duration.seconds($0).formatted(.units(allowed: [.days, .hours, .minutes], width: .abbreviated)) })
                            row(L("gateway.cpu"), g.cpuPercent.map { ($0 / 100).percent })
                            row(L("gateway.ram"), g.ramPercent.map { ($0 / 100).percent })
                            row(L("gateway.flash"), g.flashPercent.map { ($0 / 100).percent })
                            row(L("gateway.flashWear"), g.flashWearPercent.map { ($0 / 100).percent })
                        }
                    } else { Text("—") }
                }
                ForEach(model.meters) { m in
                    Card(title: (m.kind == "production" ? L("meter.production") : m.kind == "consumption"
                                 ? L("meter.consumption") : L("meter.unknown")) + " · …" + m.serial.suffix(4)) {
                        Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 6) {
                            row(L("meter.power"), m.totalKW.kW)
                            row(L("meter.phases"), [m.l1KW, m.l2KW].map { $0?.kW ?? "—" }.joined(separator: " / "))
                            row(L("meter.voltage"), m.l12Volts.map { $0.formatted(.number.precision(.fractionLength(1))) + " V" })
                            row(L("meter.current"), [m.l1Amps, m.l2Amps].map {
                                $0.map { $0.formatted(.number.precision(.fractionLength(2))) + " A" } ?? "—" }.joined(separator: " / "))
                            row(L("meter.pf"), m.powerFactor?.formatted(.number.precision(.fractionLength(3))))
                            row(L("meter.frequency"), m.frequencyHz.map { $0.formatted(.number.precision(.fractionLength(2))) + " Hz" })
                            row(L("meter.imported"), m.importedKWh?.kWh)
                            row(L("meter.exported"), m.exportedKWh?.kWh)
                            row(L("meter.net"), m.netKWh?.kWh)
                        }
                    }
                }
            }
            .padding(20)
        }
    }

    func row(_ label: String, _ value: String?) -> some View {
        GridRow {
            Text(label).foregroundStyle(.secondary)
            Text(value ?? "—").monospacedDigit().textSelection(.enabled)
        }
    }
}

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var host = ""
    @State private var hostSaved = false
    @State private var language = AppLanguage.current
    @State private var languageChanged = false

    var body: some View {
        @Bindable var model = model
        Form {
            Section(L("settings.connection")) {
                HStack {
                    TextField(L("settings.pvsHost"), text: $host, prompt: Text(verbatim: "https://192.168.1.10"))
                    Button(L("action.save")) { hostSaved = (try? model.writePVSHost(host)) != nil }
                }
                if hostSaved { Text(L("settings.pvsHost.restart")).font(.caption).foregroundStyle(.secondary) }
                TextField(L("settings.apiAddress"), text: $model.apiAddress)
            }
            Section(L("settings.display")) {
                TextField(L("settings.ratedKW"), value: $model.ratedKW, format: .number.precision(.fractionLength(1)))
                Stepper(value: $model.refreshSeconds, in: 5...60, step: 5) {
                    Text(L("settings.refresh")) + Text(" ") + Text(Int(model.refreshSeconds), format: .number) + Text(" s")
                }
                Picker(L("settings.language"), selection: $language) {
                    ForEach(AppLanguage.allCases) { Text($0.label).tag($0) }
                }
                .onChange(of: language) { _, new in new.apply(); languageChanged = true }
                if languageChanged { Text(L("settings.language.restart")).font(.caption).foregroundStyle(.secondary) }
            }
            Section(L("settings.about")) {
                LabeledContent(L("settings.appVersion"), value: AppVersion.display)
                LabeledContent(L("settings.daemonVersion"),
                               value: model.status.map { $0.version ?? L("settings.daemonVersion.unknown") } ?? "—")
                if let d = model.status?.version, d != AppVersion.version {
                    Label(L("settings.versionMismatch"), systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange).font(.callout)
                } else if model.status != nil, model.status?.version == nil {
                    Label(L("settings.daemonVersion.old"), systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange).font(.callout)
                }
            }
        }
        .formStyle(.grouped)
        .onAppear { host = model.readPVSHost() }
    }
}

struct MenuBarView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Image(systemName: "sun.max.fill").foregroundStyle(Palette.solar)
                Text("SunPulse").font(.headline)
                Spacer()
                if model.connection != .online { Text(L("conn.short.offline")).font(.caption).foregroundStyle(.red) }
            }
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                row(L("menu.producing"), model.live?.pvKW.kW)
                row(L("menu.homeLoad"), model.live?.loadKW?.kW)
                if let g = model.live?.gridKW {
                    row(g >= 0 ? L("menu.gridIn") : L("menu.gridOut"), abs(g).kW)
                } else { row(L("series.grid"), nil) }
                row(L("menu.todaySolar"), model.today?.pvKWh.kWh)
            }
            Divider()
            HStack {
                Button(L("menu.open")) {
                    openWindow(id: "main")
                    NSApp.activate(ignoringOtherApps: true)
                }
                Spacer()
                Button(L("menu.quit")) { NSApp.terminate(nil) }
            }
        }
        .padding(14)
        .frame(width: 260)
    }

    func row(_ label: String, _ value: String?) -> some View {
        GridRow {
            Text(label).foregroundStyle(.secondary)
            Text(value ?? "—").monospacedDigit().fontWeight(.medium)
        }
    }
}
