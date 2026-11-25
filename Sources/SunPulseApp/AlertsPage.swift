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
        Page(header: nil) {
            NotificationPermissionCard().card()
            if open.isEmpty {
                HStack(spacing: 10) {
                    Image(systemName: "checkmark.seal.fill").font(.system(size: 22)).foregroundStyle(T.export)
                    Text(L("alerts.empty")).foregroundStyle(T.text2)
                    Spacer()
                }
                .card()
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    CardTitle(text: L("alerts.open") + " · \(open.filter { $0.parentID == nil }.count)")
                    ForEach(open) { a in
                        AlertRowView(alert: a, nested: a.parentID != nil)
                        if a.id != open.last?.id { Divider().overlay(T.stroke) }
                    }
                }
                .card()
            }
            historyCard
        }
        .task { await NotificationAuth.shared.requestIfUndecided() }
        .task(id: "\(level)|\(code)|\(from.timeIntervalSince1970)|\(to.timeIntervalSince1970)") { await loadHistory() }
    }

    // MARK: History

    /// Rows shown; the rest is in the CSV.
    static let historyLimit = 300

    var historyCard: some View {
        let rows = Array(history.prefix(Self.historyLimit))
        return VStack(alignment: .leading, spacing: 12) {
            // Title and export stay put while the list scrolls.
            HStack(spacing: 10) {
                CardTitle(text: L("alerts.history") + " · \(history.count)")
                if loading { ProgressView().controlSize(.small) }
                Spacer(minLength: 8)
                Button { export() } label: { Label(L("alerts.export"), systemImage: "square.and.arrow.up") }
                    .disabled(history.isEmpty)
            }
            FlowLayout(spacing: 10) {
                filter(L("alerts.filter.level"), width: 96) {
                    choice($level, [("", L("alerts.filter.all"))] + ["critical", "warning", "info"].map { ($0, AlertPresentation.levelName($0)) })
                }
                filter(L("alerts.filter.rule"), width: 200) {
                    choice($code, [("", L("alerts.filter.all"))] + AlertPresentation.codes.map { ($0, AlertPresentation.ruleName($0)) })
                }
                filter(L("alerts.filter.from")) { DatePicker("", selection: $from, displayedComponents: .date) }
                filter(L("alerts.filter.to")) { DatePicker("", selection: $to, displayedComponents: .date) }
            }
            if let exportError { Text(exportError).font(.caption).foregroundStyle(T.alert) }
            if history.isEmpty && !loading {
                Text(L("alerts.history.empty")).font(.callout).foregroundStyle(T.text3).padding(.vertical, 6)
            } else if !rows.isEmpty {
                Divider().overlay(T.stroke)
                if rows.count > 8 {
                    ScrollView { historyRows(rows) }.frame(height: 8 * HistoryRow.minHeight + 40)
                } else {
                    historyRows(rows)
                }
            }
            if history.count > Self.historyLimit {
                Text(String(format: L("alerts.history.more"), history.count - Self.historyLimit)).font(.caption).foregroundStyle(T.text3)
            }
            Text(L("alerts.history.note")).font(.caption).foregroundStyle(T.text3)
        }
        .card()
    }

    func historyRows(_ rows: [APIAlert]) -> some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(rows) { a in
                HistoryRow(alert: a)
                if a.id != rows.last?.id { Divider().overlay(T.stroke.opacity(0.6)) }
            }
        }
    }

    /// A drop-down of (value, title) pairs; the title of the current value is the button label.
    func choice(_ value: Binding<String>, _ options: [(String, String)]) -> some View {
        Menu {
            ForEach(options, id: \.0) { o in
                Button { value.wrappedValue = o.0 } label: {
                    if o.0 == value.wrappedValue { Label(o.1, systemImage: "checkmark") } else { Text(o.1) }
                }
            }
        } label: {
            Text(options.first { $0.0 == value.wrappedValue }?.1 ?? "")
        }
        .menuStyle(FilterMenuStyle())
    }

    /// "级别 [全部 ▾]": label and control as one unit, so the row wraps between filters.
    func filter<C: View>(_ label: String, width: CGFloat? = nil, @ViewBuilder _ control: () -> C) -> some View {
        HStack(spacing: 6) {
            Text(label).font(.system(size: 12)).foregroundStyle(T.text2)
            if let width {
                control().frame(width: width)
            } else {
                control().labelsHidden().fixedSize()
            }
        }
        .padding(.vertical, 1)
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

/// Filter drop-down drawn by SwiftUI (AppKit's pop-up kept the system's dark text colour when the
/// app was set to light, leaving the title unreadable).
struct FilterMenuStyle: MenuStyle {
    func makeBody(configuration: Configuration) -> some View {
        Menu(configuration)
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .overlay(alignment: .trailing) {
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(T.text2).padding(.trailing, 8).allowsHitTesting(false)
            }
            .padding(.leading, 9).padding(.trailing, 22).padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: 6).fill(T.text.opacity(0.06)))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(T.stroke))
            .foregroundStyle(T.text)
            .font(.system(size: 12))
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
                    Text(String(format: L("alerts.since"), AlertPresentation.time(a.start), a.minutes(now: Date())))
                        .foregroundStyle(T.text2)
                }
                .font(.system(size: 11))
                if nested { Text(L("alerts.nested")).font(.caption).foregroundStyle(T.text3) }
                if a.code == AlertEvent.Code.gatewayOffline.rawValue {
                    Text(L("alerts.offline.gapNote")).font(.caption).foregroundStyle(T.text3)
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
                    .buttonStyle(.borderedProminent).tint(a.level == "critical" ? T.alert : T.warn)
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
            .menuStyle(.borderlessButton).fixedSize()
        }
    }
}

struct HistoryRow: View {
    @Environment(AppModel.self) private var model
    var alert: APIAlert
    static let minHeight: CGFloat = 52

    var body: some View {
        let a = alert
        HStack(alignment: .center, spacing: 12) {
            AlertIcon(level: a.level, pending: a.isPending, size: 26)
            VStack(alignment: .leading, spacing: 3) {
                Text(model.alertCenter.message(a)).font(.system(size: 13, weight: .medium)).foregroundStyle(T.text)
                    .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                Text(AlertPresentation.ruleName(a.code) + (a.parentID != nil ? " · " + L("alerts.nested.short") : ""))
                    .font(.system(size: 11)).foregroundStyle(T.text3).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .layoutPriority(1)
            VStack(alignment: .trailing, spacing: 4) {
                Text(AlertPresentation.time(a.start) + " → " + (a.resolvedAt.map(AlertPresentation.time) ?? L("alerts.ongoing")))
                    .font(T.mono(11)).foregroundStyle(T.text2)
                HStack(spacing: 6) {
                    Text(String(format: L("alerts.duration"), a.minutes(now: Date()))).font(T.mono(10)).foregroundStyle(T.text3)
                    AlertStatusChip(alert: a)
                }
            }
            .lineLimit(1)
            .fixedSize()
        }
        .padding(.vertical, 9)
        .frame(minHeight: Self.minHeight)
        .contentShape(Rectangle())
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
    static func time(_ t: Int64) -> String {
        let d = Date(timeIntervalSince1970: TimeInterval(t))
        return Calendar.current.isDateInToday(d) ? d.formatted(date: .omitted, time: .shortened)
            : d.formatted(.dateTime.month(.abbreviated).day().hour().minute())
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
                    Text(String(format: L("alerts.since"), AlertPresentation.time(a.start), a.minutes(now: Date()))
                         + (critical.count > 1 ? " · " + String(format: L("alerts.banner.more"), critical.count - 1) : ""))
                        .font(.system(size: 11)).opacity(0.85)
                }
                Spacer()
                if !a.isAcknowledged {
                    Button(L("alerts.ack")) { Task { await model.alertCenter.acknowledge(a, client: model.client()) } }
                        .buttonStyle(.bordered).tint(.white)
                }
                if model.section != .alerts {
                    Button(L("alerts.banner.view")) { model.section = .alerts }.buttonStyle(.bordered).tint(.white)
                }
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 14).padding(.vertical, 8)
            .background(Color(nsColor: NSColor(hex: 0xD92D3A)))
            .accessibilityElement(children: .combine)
        }
    }
}
