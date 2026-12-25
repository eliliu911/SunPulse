import AppKit
import SwiftUI
import SunPulseClient
import SunPulseKit
import SunPulseStore
import UniformTypeIdentifiers

// MARK: - Alerts page

/// Current alerts (critical pinned on top, dependent alerts nested under gateway offline) with
/// acknowledge / mute, then the history with filters and CSV export.
struct AlertsPage: View {
    @Environment(AppModel.self) private var model
    @State private var history: [APIAlert] = []
    @State private var loading = false
    @State private var level = ""
    @State private var code = ""
    @State private var from = Calendar.current.date(byAdding: .day, value: -30, to: LocalDay.start(Date()))!
    @State private var to = Date()
    @State private var exportError: String?

    var center: AlertCenter { model.alertCenter }

    var body: some View {
        let open = AlertPresentation.ordered(center.openAlerts)
        Form {
            Section { } header: { PageHeader(subtitle: nil) }
            // README screenshots: the permission card shows this Mac's own notification state.
            if !ScreenshotDemo.isOn { Section { NotificationPermissionCard() } }
            Section {
                if let error = model.status?.alertError {
                    Label {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(L("alerts.failed.all"))
                            Text(error).font(T.mono(10)).foregroundStyle(T.text3).textSelection(.enabled).lineLimit(3)
                        }
                    } icon: { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(T.warn) }
                } else if open.isEmpty {
                    Label { Text(L("alerts.empty")).foregroundStyle(.secondary) } icon: {
                        Image(systemName: "checkmark.seal.fill").foregroundStyle(T.export)
                    }
                }
                ForEach(open) { a in AlertRowView(alert: a, nested: a.parentID != nil) }
            } header: {
                Text(L("alerts.open") + " · \(open.filter { $0.parentID == nil }.count)")
            }
            historySections
        }
        .sunPulseForm()
        .frame(maxWidth: 1500)
        .frame(maxWidth: .infinity)
        .task { await NotificationAuth.shared.requestIfUndecided() }
        .task(id: "\(level)|\(code)|\(from.timeIntervalSince1970)|\(to.timeIntervalSince1970)") { await loadHistory() }
    }

    // MARK: History

    /// Rows in the table; the rest is in the CSV.
    static let historyLimit = 300

    @ViewBuilder var historySections: some View {
        Section {
            Picker(L("alerts.filter.level"), selection: $level) {
                Text(L("alerts.filter.all")).tag("")
                ForEach(["critical", "warning", "info"], id: \.self) { Text(AlertPresentation.levelName($0)).tag($0) }
            }
            .borderlessMenu().formRow(L("alerts.filter.level"))
            Picker(L("alerts.filter.rule"), selection: $code) {
                Text(L("alerts.filter.all")).tag("")
                ForEach(AlertPresentation.codes, id: \.self) { Text(AlertPresentation.ruleName($0)).tag($0) }
            }
            .borderlessMenu().formRow(L("alerts.filter.rule"))
            BorderlessDatePicker(L("alerts.filter.from"), selection: $from).formRow(L("alerts.filter.from"))
            BorderlessDatePicker(L("alerts.filter.to"), selection: $to).formRow(L("alerts.filter.to"))
            LabeledContent(L("alerts.export.title")) {
                Button { export() } label: { Label(L("alerts.export"), systemImage: "square.and.arrow.up") }
                    .nativeButton()
                    .disabled(history.isEmpty)
            }
        } header: {
            Text(L("alerts.history.filters"))
        }
        Section {
            if history.isEmpty && !loading {
                Text(L("alerts.history.empty")).foregroundStyle(.secondary)
            } else {
                AlertHistoryTable(rows: Array(history.prefix(Self.historyLimit)))
                    .frame(height: min(CGFloat(history.prefix(Self.historyLimit).count) * 26 + 32, 420))
                    .listRowInsets(EdgeInsets())
            }
        } header: {
            HStack(alignment: .firstTextBaseline) {
                Text(L("alerts.history") + " · \(history.count)")
                if loading { ProgressView().controlSize(.mini) }
                Spacer()
            }
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                if let exportError { Text(exportError).foregroundStyle(T.alert) }
                if history.count > Self.historyLimit {
                    Text(String(format: L("alerts.history.more"), history.count - Self.historyLimit))
                }
                Text(L("alerts.history.note"))
            }
        }
    }

    /// Range: whole local days from `from` to the end of `to`.
    var range: (Date, Date) {
        let a = LocalDay.start(from)
        let b = Calendar.current.date(byAdding: .day, value: 1, to: LocalDay.start(to))!
        return (a, max(b, a.addingTimeInterval(86_400)))
    }

    func loadHistory() async {
        loading = true
        defer { loading = false }
        let (a, b) = range
        var rows: [APIAlert] = []
        if code != AlertEvent.Code.serviceStopped.rawValue {
            rows = (try? await model.client().alerts(level: level.isEmpty ? nil : level, code: code.isEmpty ? nil : code,
                                                     from: a, to: b, limit: 5000)) ?? []
            rows.removeAll { $0.code == AlertEvent.Code.serviceStopped.rawValue }
        }
        // service.stopped lives in the app's database (sunpulsed was the one down).
        if code.isEmpty || code == AlertEvent.Code.serviceStopped.rawValue, level.isEmpty || level == "critical",
           let db = SiteStore.shared.db {
            let local = (try? db.alerts(AlertFilter(code: AlertEvent.Code.serviceStopped.rawValue, from: Int64(a.timeIntervalSince1970),
                                                    to: Int64(b.timeIntervalSince1970), limit: 1000))) ?? []
            rows += local.map(AlertCenter.apiAlert)
        }
        history = rows.sorted { ($0.raisedAt, $0.id) > ($1.raisedAt, $1.id) }
    }

    func export() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.nameFieldStringValue = "SunPulse-alerts-\(LocalDay.string(range.0))-\(LocalDay.string(to)).csv"
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        func t(_ v: Int64?) -> String { v.map { f.string(from: Date(timeIntervalSince1970: TimeInterval($0))) } ?? "" }
        var rows = [[L("alerts.csv.id"), L("alerts.csv.level"), L("alerts.csv.rule"), L("alerts.csv.device"), L("alerts.csv.message"),
                     L("alerts.csv.status"), L("alerts.csv.started"), L("alerts.csv.raised"), L("alerts.csv.acked"),
                     L("alerts.csv.resolved"), L("alerts.csv.minutes")]]
        for a in history {
            rows.append([String(a.id), AlertPresentation.levelName(a.level), AlertPresentation.ruleName(a.code), a.deviceSerial ?? "",
                         center.message(a), AlertPresentation.statusName(a, now: Date()), t(a.start), t(a.raisedAt), t(a.ackedAt),
                         t(a.resolvedAt), String(a.minutes(now: Date()))])
        }
        do {
            // BOM so spreadsheet apps read the Chinese text as UTF-8.
            try (Data([0xEF, 0xBB, 0xBF]) + Data(AlertCSV.csv(rows).utf8)).write(to: url, options: .atomic)
            exportError = nil
        } catch { exportError = error.localizedDescription }
    }
}

/// One current alert: what, since when, state, and the acknowledge / mute controls.
struct AlertRowView: View {
    @Environment(AppModel.self) private var model
    var alert: APIAlert
    var nested = false

    var body: some View {
        let a = alert
        HStack(alignment: .top, spacing: 12) {
            if nested { Image(systemName: "arrow.turn.down.right").foregroundStyle(T.text3).frame(width: 18).padding(.top, 6) }
            AlertIcon(level: a.level, pending: a.isPending)
            VStack(alignment: .leading, spacing: 4) {
                Text(model.alertCenter.message(a)).font(.system(size: 13, weight: .medium)).foregroundStyle(T.text)
                HStack(spacing: 8) {
                    AlertStatusChip(alert: a)
                    Text(AlertPresentation.ruleName(a.code)).foregroundStyle(T.text3)
                    Text(String(format: L("alerts.since"), AlertPresentation.time(a.start), AlertPresentation.lasted(a, now: Date())))
                        .foregroundStyle(T.text2)
                }
                .font(.system(size: 11))
                if nested { Text(L("alerts.nested")).font(.caption).foregroundStyle(T.text3) }
                if a.code == AlertEvent.Code.gatewayOffline.rawValue {
                    Text(L("alerts.offline.gapNote")).font(.caption).foregroundStyle(T.text3)
                }
                if a.code == AlertEvent.Code.ruleFailed.rawValue {
                    let rules = (a.params["rules"] ?? "").split(separator: ",").map { AlertPresentation.ruleName(String($0)) }
                    Text(String(format: L("alerts.failed.rules"), rules.formatted(.list(type: .and, width: .narrow).locale(uiLocale))))
                        .font(.caption).foregroundStyle(T.text3)
                    if let e = a.params["error"] {
                        Text(e).font(T.mono(10)).foregroundStyle(T.text3).textSelection(.enabled).lineLimit(2)
                    }
                }
            }
            Spacer()
            if !nested { controls }
        }
        .padding(.leading, nested ? 18 : 0)
        .opacity(nested ? 0.8 : 1)
    }

    @ViewBuilder var controls: some View {
        let a = alert, c = model.alertCenter
        HStack(spacing: 8) {
            if !a.isAcknowledged && !a.isPending {
                Button(L("alerts.ack")) { Task { await c.acknowledge(a, client: model.client()) } }
                    .nativeButton(prominent: true).tint(a.level == "critical" ? T.alert : nil)
            }
            Menu {
                if a.isMuted(at: Date()) {
                    Button(L("alerts.unmute")) { Task { await c.unmute(a, client: model.client()) } }
                    Divider()
                }
                Button(L("alerts.mute.hour")) { Task { await c.mute(a, .hour, client: model.client()) } }
                Button(L("alerts.mute.today")) { Task { await c.mute(a, .today, client: model.client()) } }
                Button(L("alerts.mute.recovery")) { Task { await c.mute(a, .untilRecovery, client: model.client()) } }
            } label: {
                Label(a.isMuted(at: Date()) ? L("alerts.muted") : L("alerts.mute"),
                      systemImage: a.isMuted(at: Date()) ? "bell.slash.fill" : "bell.slash")
            }
            .fixedSize()
        }
    }
}

/// Alert history as a native table: sortable columns, fixed header, its own scrolling.
struct AlertHistoryTable: View {
    @Environment(AppModel.self) private var model
    var rows: [APIAlert]
    @State private var selection: Set<APIAlert.ID> = []
    @State private var order = [KeyPathComparator(\APIAlert.raisedAt, order: .reverse)]

    var body: some View {
        let now = Date()
        Table(rows.sorted(using: order), selection: $selection, sortOrder: $order) {
            TableColumn(L("alerts.col.alert"), value: \.level) { a in
                HStack(spacing: 8) {
                    Image(systemName: a.isPending ? "clock.badge.exclamationmark.fill" : AlertPresentation.icon(a.level))
                        .foregroundStyle(a.isPending ? T.warn : AlertPresentation.color(a.level))
                    Text(model.alertCenter.message(a)).lineLimit(1).help(model.alertCenter.message(a))
                }
            }
            .width(min: 200, ideal: 250)
            TableColumn(L("alerts.col.rule"), value: \.code) { a in
                Text(AlertPresentation.ruleName(a.code) + (a.parentID != nil ? " · " + L("alerts.nested.short") : ""))
                    .foregroundStyle(.secondary).lineLimit(1)
            }
            .width(min: 80, ideal: 100)
            TableColumn(L("alerts.col.start"), value: \.raisedAt) { a in
                Text(AlertPresentation.time(a.start)).monospacedDigit()
            }
            .width(min: 70, ideal: 80)
            TableColumn(L("alerts.col.end")) { a in
                Text(a.resolvedAt.map(AlertPresentation.time) ?? L("alerts.ongoing")).monospacedDigit()
                    .foregroundStyle(a.resolvedAt == nil ? AnyShapeStyle(T.warn) : AnyShapeStyle(.primary))
            }
            .width(min: 70, ideal: 80)
            TableColumn(L("alerts.col.duration")) { a in
                Text(AlertPresentation.lasted(a, now: now)).monospacedDigit().foregroundStyle(.secondary)
            }
            .width(min: 54, ideal: 96)
            TableColumn(L("alerts.col.status")) { a in AlertStatusChip(alert: a) }
                .width(min: 56, ideal: 64)
        }
        .tableStyle(.inset(alternatesRowBackgrounds: true))
        .scrollContentBackground(.hidden)
    }
}

struct AlertIcon: View {
    var level: String
    var pending = false
    var size: CGFloat = 30
    var body: some View {
        let color = pending ? T.warn : AlertPresentation.color(level)
        Image(systemName: pending ? "clock.badge.exclamationmark.fill" : AlertPresentation.icon(level))
            .font(.system(size: size * 0.58, weight: .semibold)).foregroundStyle(color)
            .frame(width: size, height: size).background(RoundedRectangle(cornerRadius: size * 0.27).fill(color.opacity(0.15)))
    }
}

struct AlertStatusChip: View {
    var alert: APIAlert
    var body: some View {
        let (text, color) = AlertPresentation.status(alert, now: Date())
        Text(text).font(.system(size: 10, weight: .semibold)).foregroundStyle(color)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(Capsule().fill(color.opacity(0.14)))
    }
}

enum AlertPresentation {
    static let levelRank = ["critical": 0, "warning": 1, "info": 2]

    /// Critical first (pinned), then warning, then info; newest first within a level; children
    /// directly under their parent.
    static func ordered(_ open: [APIAlert]) -> [APIAlert] {
        let ids = Set(open.map(\.id))
        let top = open.filter { $0.parentID == nil || !ids.contains($0.parentID!) }.sorted {
            let r0 = rank($0), r1 = rank($1)
            return r0 != r1 ? r0 < r1 : $0.raisedAt > $1.raisedAt
        }
        var out: [APIAlert] = []
        for t in top {
            out.append(t)
            out += open.filter { $0.parentID == t.id }.sorted { $0.raisedAt > $1.raisedAt }
        }
        return out
    }
    static func rank(_ a: APIAlert) -> Int { a.isPending ? 1 : levelRank[a.level] ?? 3 }

    static let codes: [String] = AlertEvent.Code.allCases.map(\.rawValue)

    static func levelName(_ l: String) -> String {
        switch l {
        case "critical": L("alerts.level.critical")
        case "warning": L("alerts.level.warning")
        default: L("alerts.level.info")
        }
    }
    static func ruleName(_ code: String) -> String {
        let key = "alerts.rule." + code
        let s = LD(key)
        return s == key ? code : s
    }
    static func status(_ a: APIAlert, now: Date) -> (String, Color) {
        if !a.isOpen { return (L("alerts.status.resolved"), T.export) }
        if a.clearingSince != nil { return (L("alerts.status.clearing"), T.export) }
        if a.isMuted(at: now) { return (L("alerts.status.muted"), T.text2) }
        if a.isPending { return (L("alerts.status.pending"), T.warn) }
        if a.isAcknowledged { return (L("alerts.status.acknowledged"), T.text2) }
        return (L("alerts.status.active"), color(a.level))
    }
    static func statusName(_ a: APIAlert, now: Date) -> String { status(a, now: now).0 }
    static func icon(_ level: String) -> String {
        level == "critical" ? "xmark.octagon.fill" : level == "warning" ? "exclamationmark.triangle.fill" : "info.circle.fill"
    }
    static func color(_ level: String) -> Color { level == "critical" ? T.alert : level == "warning" ? T.warn : T.home }
    static func lasted(_ a: APIAlert, now: Date) -> String { AlertEvent.duration(minutes: a.minutes(now: now), locale: uiLocale) }
    static func time(_ t: Int64) -> String {
        let d = Date(timeIntervalSince1970: TimeInterval(t))
        return Calendar.current.isDateInToday(d) ? d.formatted(.site(date: .omitted, time: .shortened))
            : d.formatted(.site.month(.abbreviated).day().hour().minute())
    }
}

/// Red bar at the top of every page while a critical alert is open.
struct CriticalAlertBanner: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        let critical = model.alertCenter.openCritical
        if let a = critical.first {
            HStack(spacing: 10) {
                Image(systemName: "xmark.octagon.fill")
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.alertCenter.message(a)).font(.system(size: 13, weight: .semibold))
                    Text(String(format: L("alerts.since"), AlertPresentation.time(a.start), AlertPresentation.lasted(a, now: Date()))
                         + (critical.count > 1 ? " · " + String(format: L("alerts.banner.more"), critical.count - 1) : ""))
                        .font(.system(size: 11)).opacity(0.85)
                }
                Spacer()
                if !a.isAcknowledged {
                    Button(L("alerts.ack")) { Task { await model.alertCenter.acknowledge(a, client: model.client()) } }
                        .nativeButton().tint(.white)
                }
                if model.section != .alerts {
                    Button(L("alerts.banner.view")) { model.section = .alerts }.nativeButton().tint(.white)
                }
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 14).padding(.vertical, 8)
            .bannerBackground(Color(nsColor: NSColor(hex: 0xD92D3A)))
            .accessibilityElement(children: .combine)
        }
    }
}
