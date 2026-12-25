import Charts
import SwiftUI
import SunPulseClient
import SunPulseKit
import SunPulseStore

/// Heat colour on a 0…1 scale: #141B2B → gold (0.5) → bright (1).
/// Daytime: watts / the panel nameplate (Settings, else 320 W). Sleeping: today's kWh / the best panel's kWh today.
enum Heat {
    static func color(_ f: Double, dark: Bool) -> Color {
        let stops: [(Double, UInt32)] = dark
            ? [(0, 0x141B2B), (0.5, 0xF5B841), (1, 0xFFE08A)]
            : [(0, 0xD6DCE8), (0.5, 0xF2B233), (1, 0xFFE08A)]
        let x = min(max(f.isFinite ? f : 0, 0), 1)
        let (a, b) = x <= 0.5 ? (stops[0], stops[1]) : (stops[1], stops[2])
        let t = (x - a.0) / (b.0 - a.0)
        func ch(_ v: UInt32, _ s: UInt32) -> Double { Double((v >> s) & 0xFF) / 255 }
        return Color(.sRGB, red: ch(a.1, 16) + (ch(b.1, 16) - ch(a.1, 16)) * t,
                     green: ch(a.1, 8) + (ch(b.1, 8) - ch(a.1, 8)) * t,
                     blue: ch(a.1, 0) + (ch(b.1, 0) - ch(a.1, 0)) * t)
    }
}

extension PanelStatus {
    var title: String {
        switch self {
        case .producing: L("panel.status.producing")
        case .low: L("panel.status.low")
        case .offline: L("panel.status.offline")
        case .sleeping: L("panel.status.sleeping")
        }
    }
    var color: Color {
        switch self {
        case .producing: T.export
        case .low: T.alert
        case .offline: T.alert
        case .sleeping: T.sleep
        }
    }
}

/// Display sections for the heatmap: the user's groups in order, then unassigned panels. With no
/// groups at all, a single implicit "all panels" group.
struct GroupSection: Identifiable {
    var id: Int64? // nil = unassigned / all
    var title: String
    var panels: [PanelInfo]
}

func groupSections(_ panels: [PanelInfo], groups: [PanelGroup]) -> [GroupSection] {
    guard !groups.isEmpty else { return [GroupSection(id: nil, title: L("panels.group.unassigned"), panels: panels)] }
    let known = Set(groups.map(\.id))
    var out = groups.map { g in GroupSection(id: g.id, title: groupTitle(g), panels: panels.filter { $0.groupID == g.id }) }
    let rest = panels.filter { $0.groupID.map { !known.contains($0) } ?? true }
    if !rest.isEmpty { out.append(GroupSection(id: nil, title: L("panels.group.unassigned"), panels: rest)) }
    return out
}

func groupTitle(_ g: PanelGroup) -> String {
    var parts = [g.name]
    if let az = g.azimuth {
        parts.append("\(Int(az))°" + (g.tilt.map { " / \(Int($0))°" } ?? ""))
    } else if let o = g.orientation, !o.isEmpty {
        parts.append(Orientation.title(o))
    }
    return parts.joined(separator: " · ")
}

func groupName(_ id: Int64?, _ groups: [PanelGroup]) -> String {
    guard let id, let g = groups.first(where: { $0.id == id }) else {
        return L("panels.group.unassigned")
    }
    return g.name
}

/// Optional compass orientation of a group (stored as N, NE, E, … or "flat").
enum Orientation {
    static let all = ["S", "SW", "W", "NW", "N", "NE", "E", "SE", "flat"]
    static func title(_ code: String) -> String {
        switch code {
        case "S": L("orientation.S"); case "SW": L("orientation.SW"); case "W": L("orientation.W")
        case "NW": L("orientation.NW"); case "N": L("orientation.N"); case "NE": L("orientation.NE")
        case "E": L("orientation.E"); case "SE": L("orientation.SE"); case "flat": L("orientation.flat")
        default: code
        }
    }
}

extension PanelInfo {
    /// Power for display: "—" unless the panel is reporting.
    var wattsText: String { isReporting ? (inverter.acKW * 1000).fixed(0) : "—" }
}

/// Panels grouped by roof, as tiles shaped like modules.
struct PanelHeatmap: View {
    var summary: PanelSummary
    var scaleW: Double = AppModel.defaultNameplateW
    var groups: [PanelGroup] = []
    var selected: String?
    var tileWidth: CGFloat = 34
    /// Replaces the group titles (one section of leftovers, e.g. panels not on the roof plan).
    var sectionTitle: String? = nil
    var onTap: (PanelInfo) -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(groupSections(summary.panels, groups: groups)) { sec in
                let panels = sec.panels
                if !panels.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text((sectionTitle ?? sec.title) + " · \(panels.count)").font(.system(size: 10, weight: .semibold)).tracking(1).foregroundStyle(T.text3)
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: tileWidth, maximum: tileWidth), spacing: 5)], alignment: .leading, spacing: 5) {
                            ForEach(panels) { tile($0) }
                        }
                    }
                }
            }
        }
    }

    func tile(_ p: PanelInfo) -> some View {
        let byEnergy = summary.isSleeping
        let kWh = p.inverter.todayKWh ?? 0
        let w = p.isReporting ? p.inverter.acKW * 1000 : 0
        let f = byEnergy ? kWh / max(summary.maxTodayKWh, 0.001) : w / scaleW
        let fill = Heat.color(f, dark: scheme == .dark)
        let caption = byEnergy ? kWh.fixed(kWh < 10 ? 2 : 1) : p.isReporting ? "\(Int(w.rounded()))" : "—"
        let lineColor = Color.black.opacity(0.12)
        return Button { onTap(p) } label: {
            ZStack {
                RoundedRectangle(cornerRadius: 3).fill(fill)
                VStack(spacing: 0) { ForEach(0..<5) { _ in Spacer(); Rectangle().fill(lineColor).frame(height: 0.5) }; Spacer() }
                HStack(spacing: 0) { Spacer(); Rectangle().fill(lineColor).frame(width: 0.5); Spacer(); Rectangle().fill(lineColor).frame(width: 0.5); Spacer() }
                VStack(spacing: 1) {
                    Text(p.label).font(T.mono(8, .semibold))
                    Text(caption).font(T.mono(8))
                }
                .foregroundStyle(f > 0.38 ? Color.black.opacity(0.75) : T.text.opacity(0.85))
                if p.status == .low || p.status == .offline {
                    Circle().fill(p.status.color).frame(width: 6, height: 6).shadow(color: p.status.color, radius: 3)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing).padding(2)
                }
            }
            .frame(width: tileWidth, height: tileWidth * 1.55)
            .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(selected == p.id ? T.home : T.stroke, lineWidth: selected == p.id ? 2 : 1))
            .shadow(color: fill.opacity(scheme == .dark && f > 0.2 ? 0.35 : 0), radius: 5)
        }
        .buttonStyle(.plain)
        .help(p.label + " · " + (byEnergy ? kWh.fixed(2) + " kWh" : p.wattsText + " W") + " · " + p.status.title)
    }
}

struct HeatLegend: View {
    var sleeping: Bool
    var maxKWh: Double
    var scaleW: Double = AppModel.defaultNameplateW
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        HStack(spacing: 6) {
            Text(sleeping ? "0 kWh" : "0 W").font(T.mono(9)).foregroundStyle(T.text3)
            LinearGradient(colors: [0, 0.25, 0.5, 0.75, 1].map { Heat.color($0, dark: scheme == .dark) }, startPoint: .leading, endPoint: .trailing)
                .frame(width: 110, height: 6).clipShape(Capsule())
            Text(sleeping ? maxKWh.fixed(2) + " kWh" : "\(Int(scaleW)) W").font(T.mono(9)).foregroundStyle(T.text3)
            Circle().fill(T.alert).frame(width: 6, height: 6).padding(.leading, 8)
            Text(L("panels.legend.attention")).font(.system(size: 10)).foregroundStyle(T.text2)
        }
    }
}

/// Overview / Panels heatmap card.
struct PanelHeatmapCard: View {
    @Environment(AppModel.self) private var model
    var compact: Bool

    var body: some View {
        let s = Self.preview(model.shownPanelSummary)
        let night = model.dayPhase(at: model.replayTime ?? Date()).isNight
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                CardTitle(text: L("panels.heatmap"))
                Spacer()
                if !s.panels.isEmpty {
                    if let t = model.replayTime { Chip(text: L("status.replay") + " · " + Clock.hm(t), dot: T.warn) }
                    Text(stats(s)).font(T.mono(10)).foregroundStyle(T.text2)
                    if s.isSleeping || night {
                        HStack(spacing: 4) {
                            Image(systemName: "moon.stars.fill").font(.system(size: 11)).foregroundStyle(T.moon)
                            Chip(text: L("panels.sleepingChip"), dot: T.sleep)
                        }
                    }
                }
            }
            if s.panels.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: night ? "moon.stars" : "sun.horizon").font(.system(size: 22))
                        .foregroundStyle(night ? T.moon : T.solar)
                    Text(L("panels.none")).font(.system(size: 13, weight: .semibold)).foregroundStyle(T.text)
                }
                .frame(maxWidth: .infinity, minHeight: compact ? 120 : 220)
            } else if let layout = model.roofLayout, !model.orientations.isEmpty {
                plan(RoofPlan(layout: layout, orientations: model.orientations, azimuthOffset: model.roofAzimuthOffset), s)
            } else {
                PanelHeatmap(summary: s, scaleW: model.colorScaleW, groups: model.panelGroups, selected: model.selectedPanel, tileWidth: compact ? 30 : 40, onTap: open)
                HeatLegend(sleeping: s.isSleeping, maxKWh: s.maxTodayKWh, scaleW: model.colorScaleW)
            }
        }
        .card()
        .task(id: model.isLive) { await model.keepPanelCurves() }
    }

    /// Dev builds: `-SunPulseHeatmapSleeping YES` shows the night state with today's real energy.
    static func preview(_ s: PanelSummary) -> PanelSummary {
        #if DEBUG || SUNPULSE_DEV
        guard UserDefaults.standard.bool(forKey: "SunPulseHeatmapSleeping") else { return s }
        var r = s
        for i in r.panels.indices { r.panels[i].status = .sleeping; r.panels[i].relative = nil }
        r.isSleeping = true; r.online = 0; r.medianKW = nil; r.sigmaKW = nil
        return r
        #else
        return s
        #endif
    }

    func open(_ p: PanelInfo) {
        model.selectedPanel = p.id
        if compact { model.section = .panels }
    }

    /// The roof plan with the per-facing column beside it when there is room, else stacked. The
    /// plan keeps the roof's proportions, so the card is only as tall as the drawing needs.
    @ViewBuilder func plan(_ plan: RoofPlan, _ s: PanelSummary) -> some View {
        let h: CGFloat = compact ? 420 : 480
        let top = PanelTopView(plan: plan, summary: s, scaleW: model.colorScaleW, selected: model.selectedPanel, onTap: open)
        let placed = Set(plan.panels.map(\.serial))
        let rest = s.panels.filter { !placed.contains($0.id) }
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 18) {
                top.frame(width: h * plan.aspect, height: h)
                VStack(alignment: .leading, spacing: 14) {
                    FacingSummaryList(summary: s)
                    Spacer(minLength: 0)
                    HeatLegend(sleeping: s.isSleeping, maxKWh: s.maxTodayKWh, scaleW: model.colorScaleW)
                }
                .frame(minWidth: 250, maxWidth: .infinity, maxHeight: h, alignment: .leading)
            }
            VStack(alignment: .leading, spacing: 12) {
                top.aspectRatio(plan.aspect, contentMode: .fit).frame(maxWidth: .infinity, maxHeight: h)
                HeatLegend(sleeping: s.isSleeping, maxKWh: s.maxTodayKWh, scaleW: model.colorScaleW)
            }
        }
        if !rest.isEmpty {
            PanelHeatmap(summary: { var r = s; r.panels = rest; return r }(), scaleW: model.colorScaleW, selected: model.selectedPanel,
                         tileWidth: compact ? 30 : 40, sectionTitle: L("panels.top.unplaced"), onTap: open)
        }
    }

    func stats(_ s: PanelSummary) -> String {
        if s.isSleeping { return String(format: L("panels.stats.sleeping"), s.panels.count, s.todayKWh.fixed(2)) }
        return String(format: L("panels.stats"), s.online, s.panels.count,
                      ((s.medianKW ?? 0) * 1000).fixed(0), ((s.sigmaKW ?? 0) * 1000).fixed(0))
    }
}

// MARK: - Panels page

struct PanelsPage: View {
    @Environment(AppModel.self) private var model
    enum Status: Hashable { case all, attention }
    /// A group chip: a group id, or "unassigned".
    enum GroupChip: Hashable { case group(Int64), unassigned }
    @State private var status: Status = .all
    @State private var chip: GroupChip?
    @State private var search = ""
    @State private var sort = [KeyPathComparator(\Row.label)]
    /// Column visibility / order from the table's column menu (the 序列号 column starts hidden).
    @AppStorage("panels.columns") private var columnsData = Data()
    private var columns: Binding<TableColumnCustomization<Row>> {
        Binding(get: { (try? JSONDecoder().decode(TableColumnCustomization<Row>.self, from: columnsData)) ?? TableColumnCustomization() },
                set: { columnsData = (try? JSONEncoder().encode($0)) ?? Data() })
    }

    struct Row: Identifiable {
        var info: PanelInfo
        var id: String { info.id }
        var label: String { info.label }
        var serial: String { info.inverter.serial }
        var watts: Double { info.isReporting ? info.inverter.acKW * 1000 : -1 }
        var nameplate: Double? = nil
        /// Share of the panel nameplate now (−1 when not reporting or no nameplate set).
        var share: Double { guard info.isReporting, let n = nameplate, n > 0 else { return -1 }; return info.inverter.acKW * 1000 / n }
        var dcV: Double { info.inverter.dcVolts ?? 0 }
        var dcA: Double { info.inverter.dcAmps ?? 0 }
        var temp: Double { info.inverter.heatsinkC ?? -999 }
        var today: Double { info.inverter.todayKWh ?? 0 }
        var lifetime: Double { info.inverter.lifetimeKWh ?? 0 }
        var status: String { info.status.rawValue }
        var groupKey: Int64 { info.groupID ?? -1 }
    }

    var body: some View {
        let s = model.panelSummary
        HStack(spacing: 0) {
            Page(header: nil) {
                switch Self.devOrder {
                case "hologram": PanelDisplayCard(); miniCards(s); AssignmentCard(); table(s)
                case "table": miniCards(s); table(s); AssignmentCard(); PanelDisplayCard()
                default: miniCards(s); AssignmentCard(); PanelDisplayCard(); table(s)
                }
            }
            if let sel = model.selectedPanel, let p = s.panels.first(where: { $0.id == sel }) {
                Divider().overlay(T.stroke)
                PanelInspector(panel: p, summary: s).frame(width: 340)
                    .transition(.move(edge: .trailing))
            }
        }
    }

    /// Dev screenshots: `-SunPulsePanelsFirst hologram|table` puts that card on top.
    static var devOrder: String {
        #if DEBUG || SUNPULSE_DEV
        UserDefaults.standard.string(forKey: "SunPulsePanelsFirst") ?? ""
        #else
        ""
        #endif
    }

    func miniCards(_ s: PanelSummary) -> some View {
        let total = s.panels.filter(\.isReporting).reduce(0) { $0 + $1.inverter.acKW }
        let none = s.panels.isEmpty // never seen a panel: no figures that look like real data
        return LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 12)], spacing: 12) {
            StatCard(title: L("panels.card.online"), value: none ? "—" : "\(s.online)", unit: none ? nil : "/ \(s.panels.count)",
                     sub: !none && s.isSleeping ? L("panel.status.sleeping") : nil, color: s.isSleeping ? T.sleep : T.export)
            StatCard(title: L("panels.card.total"), value: none || s.isSleeping ? "—" : total.fixed(2), unit: none || s.isSleeping ? nil : "kW", color: T.solar)
            StatCard(title: L("panels.card.median"), value: s.medianKW.map { ($0 * 1000).fixed(0) } ?? "—", unit: s.medianKW == nil ? nil : "W")
            StatCard(title: L("panels.card.sigma"), value: s.sigmaKW.map { ($0 * 1000).fixed(0) } ?? "—", unit: s.sigmaKW == nil ? nil : "W")
            StatCard(title: L("panels.card.lowest"), value: s.lowest?.label ?? "—",
                     sub: s.lowest.map { $0.wattsText + " W" }, color: s.lowest?.status == .low ? T.alert : T.text)
            StatCard(title: L("panels.card.today"), value: none ? "—" : s.todayKWh.fixed(1), unit: none ? nil : "kWh",
                     sub: none ? nil : "\(s.attention.count) " + L("panels.card.attention"), color: T.solar)
        }
    }

    func rows(_ s: PanelSummary) -> [Row] {
        s.panels.filter { p in
            switch status {
            case .all: true
            case .attention: p.status == .low || p.status == .offline
            }
        }
        .filter { p in
            switch chip {
            case nil: true
            case .group(let id): p.groupID == id
            case .unassigned: p.groupID.map { id in !model.panelGroups.contains { $0.id == id } } ?? true
            }
        }
        .filter { search.isEmpty || $0.label.localizedCaseInsensitiveContains(search) || $0.inverter.serial.localizedCaseInsensitiveContains(search) }
        .map { Row(info: $0, nameplate: model.nameplateW) }.sorted(using: sort)
    }

    /// 全部 | 需关注, then one chip per group (with counts, "未分组" for the rest), search on the right.
    func filterRow(_ s: PanelSummary) -> some View {
        let groups = model.panelGroups
        let known = Set(groups.map(\.id))
        let unassigned = s.panels.filter { $0.groupID.map { !known.contains($0) } ?? true }.count
        return HStack(alignment: .top, spacing: 12) {
            Picker("", selection: $status) {
                Text(L("panels.filter.all")).tag(Status.all)
                Text(L("panels.filter.attention")).tag(Status.attention)
            }
            .pickerStyle(.segmented).labelsHidden().fixedSize()
            if !groups.isEmpty {
                FlowLayout(spacing: 6) {
                    ForEach(groups) { g in
                        FilterChip(title: g.name, count: s.panels.filter { $0.groupID == g.id }.count,
                                   selected: chip == .group(g.id)) { chip = chip == .group(g.id) ? nil : .group(g.id) }
                    }
                    if unassigned > 0 {
                        FilterChip(title: L("panels.group.unassigned"), count: unassigned,
                                   selected: chip == .unassigned) { chip = chip == .unassigned ? nil : .unassigned }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                Spacer()
            }
            TextField(L("panels.search"), text: $search, prompt: Text(L("panels.search")))
                .textFieldStyle(.sunPulse).labelsHidden().frame(width: 180)
        }
        .onChange(of: groups.map(\.id)) { _, ids in
            if case .group(let id) = chip, !ids.contains(id) { chip = nil }
        }
    }

    func table(_ s: PanelSummary) -> some View {
        @Bindable var model = model
        let maxW = max(1, s.panels.filter(\.isReporting).map { $0.inverter.acKW * 1000 }.max() ?? 1)
        let data = rows(s)
        return VStack(alignment: .leading, spacing: 10) {
            filterRow(s)
            Table(data, selection: $model.selectedPanel, sortOrder: $sort, columnCustomization: columns) {
                Group {
                TableColumn(L("panels.col.panel"), value: \Row.label) { r in Text(r.label).font(T.mono(11, .semibold)) }.width(56).customizationID("panel")
                TableColumn(L("panels.col.location"), value: \Row.groupKey) { r in Text(groupName(r.info.groupID, model.panelGroups)).foregroundStyle(T.text2) }.width(80).customizationID("location")
                TableColumn(L("panels.col.watts"), value: \Row.watts) { r in WattsCell(row: r, maxW: maxW) }.width(min: 110, ideal: 140).customizationID("watts")
                TableColumn(L("panels.col.nameplate"), value: \Row.share) { r in
                    Text(r.share >= 0 ? (r.share * 100).fixed(0) + " %" : "—").font(T.mono(11))
                        .foregroundStyle(r.share >= 0 ? T.text2 : T.text3)
                        .help(model.nameplateW.map { String(format: L("panels.col.nameplate.help"), Int($0)) } ?? L("panels.col.nameplate.none"))
                }.width(64).customizationID("nameplate")
                }
                Group {
                TableColumn(L("panels.col.dcV"), value: \Row.dcV) { r in LastKnown(value: r.info.inverter.dcVolts?.fixed(1), info: r.info) }.width(min: 70, ideal: 110).customizationID("dcV")
                TableColumn(L("panels.col.dcA"), value: \Row.dcA) { r in LastKnown(value: r.info.inverter.dcAmps?.fixed(2), info: r.info) }.width(min: 60, ideal: 80).customizationID("dcA")
                TableColumn(L("panels.temp"), value: \Row.temp) { r in Text(r.info.inverter.heatsinkC.map { $0.fixed(0) + " °C" } ?? "—").font(T.mono(11)) }.width(60).customizationID("temp")
                TableColumn(L("panels.col.today"), value: \Row.today) { r in Text(r.info.inverter.todayKWh?.fixed(2) ?? "—").font(T.mono(11)) }.width(70).customizationID("today")
                TableColumn(L("panels.lifetime"), value: \Row.lifetime) { r in Text(r.info.inverter.lifetimeKWh?.fixed(0) ?? "—").font(T.mono(11)) }.width(80).customizationID("lifetime")
                TableColumn(L("panels.col.status"), value: \Row.status) { r in
                    HStack(spacing: 5) { Circle().fill(r.info.status.color).frame(width: 6, height: 6); Text(r.info.status.title) }
                }.width(70).customizationID("status")
                TableColumn(L("panels.serial"), value: \Row.serial) { r in Text(ScreenshotDemo.isOn ? ConnectionTest.mask(r.serial) : r.serial).font(T.mono(11)).textSelection(.enabled) }
                    .width(min: 90, ideal: 130).customizationID("serial").defaultVisibility(.hidden)
                }
            }
            .frame(minHeight: 320)
            .scrollContentBackground(.hidden)
        }
        .card()
    }
}

struct WattsCell: View {
    var row: PanelsPage.Row
    var maxW: Double
    var body: some View {
        HStack(spacing: 6) {
            Text(row.info.wattsText).font(T.mono(11)).frame(width: 34, alignment: .trailing)
                .foregroundStyle(row.info.isReporting ? T.text : T.text3)
            GeometryReader { g in
                Capsule().fill(T.solar.opacity(0.8))
                    .frame(width: row.info.isReporting ? max(2, g.size.width * row.watts / maxW) : 0, height: 5)
                    .frame(maxHeight: .infinity)
            }
        }
    }
}

/// A last-known value; when the panel is not reporting it says when that value was reported.
struct LastKnown: View {
    var value: String?
    var info: PanelInfo
    var body: some View {
        HStack(spacing: 4) {
            Text(value ?? "—").font(T.mono(11)).foregroundStyle(info.isReporting ? T.text : T.text2)
            if !info.isReporting, value != nil {
                Text(String(format: L("panels.lastReportAt"), Clock.hm(info.lastReport))).font(.system(size: 9)).foregroundStyle(T.text3)
            }
        }
    }
}

struct PanelInspector: View {
    @Environment(AppModel.self) private var model
    var panel: PanelInfo
    var summary: PanelSummary
    @State private var detail = AppModel.PanelDetail()
    @State private var showOverlay = false

    var body: some View {
        let inv = panel.inverter
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(panel.label).font(T.number(24))
                        GroupPicker(panel: panel).labelsHidden().fixedSize()
                    }
                    Spacer()
                    Button { model.selectedPanel = nil } label: { Image(systemName: "xmark") }.buttonStyle(.borderless)
                }
                HStack(alignment: .firstTextBaseline) {
                    BigNumber(value: panel.wattsText, unit: "W", size: 30, color: panel.isReporting ? T.solar : T.text3)
                    Spacer()
                    if let (r, same) = model.facingRelative(panel, summary) {
                        Text(r.formatted(.percent.precision(.fractionLength(0)).sign(strategy: .always())) + " " + LD(same ? "panels.vsFacingMedian" : "panels.vsMedian"))
                            .font(T.mono(11, .medium)).foregroundStyle(r < -0.25 ? T.alert : r < -0.10 ? T.warn : T.export)
                    } else {
                        HStack(spacing: 5) { Circle().fill(panel.status.color).frame(width: 7, height: 7); Text(panel.status.title) }
                            .font(.system(size: 11, weight: .medium)).foregroundStyle(T.text2)
                    }
                }
                if panel.status == .low {
                    warning(L("panels.lowWarning.title"), String(format: L("panels.lowWarning.detail"), Int(model.panelLowPercent)), "panel.low_output", T.alert)
                } else if panel.status == .offline {
                    warning(L("panels.offlineWarning.title"), L("panels.offlineWarning.detail"), "panel.silent", T.alert)
                }
                PanelOrientationSection(serial: panel.id, panel: panel, today: detail.today)
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 7) {
                    serialRow(inv.serial)
                    kv(L("panels.col.status"), panel.status.title)
                    kv(L("panels.lastReport"), Clock.hm(panel.lastReport) + (Calendar.current.isDateInToday(panel.lastReport) ? "" : " · " + panel.lastReport.formatted(.site.month().day())))
                    kv(L("panels.col.dcV"), inv.dcVolts.map { $0.fixed(1) + " V" }, lastKnown: true)
                    kv(L("panels.col.dcA"), inv.dcAmps.map { $0.fixed(2) + " A" }, lastKnown: true)
                    kv(L("panels.acV"), inv.acVolts.map { $0.fixed(1) + " V" }, lastKnown: true)
                    kv(L("meter.frequency"), inv.frequencyHz.map { $0.fixed(2) + " Hz" }, lastKnown: true)
                    kv(L("panels.temp"), inv.heatsinkC.map { $0.fixed(0) + " °C" })
                    kv(L("panels.col.today"), inv.todayKWh.map { $0.fixed(2) + " kWh" })
                    kv(L("panels.lifetime"), inv.lifetimeKWh.map { $0.fixed(1) + " kWh" })
                    kv(L("panels.median"), summary.medianKW.map { ($0 * 1000).fixed(0) + " W" })
                    kv(L("panels.model"), inv.model)
                }
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        CardTitle(text: L("panels.curve"))
                        Spacer()
                        Button { showOverlay = true } label: {
                            Label(L("overlay.button"), systemImage: "chart.line.uptrend.xyaxis").font(.system(size: 11))
                        }
                        .buttonStyle(.borderless)
                    }
                    SteadyChart(data: CurveData(median: detail.median, today: detail.today, now: Self.fiveMinutes(Date()))) { d in
                        Chart {
                            RuleMark(x: .value(L("chart.time"), d.now)).foregroundStyle(T.text3.opacity(0.6))
                                .lineStyle(StrokeStyle(lineWidth: 1, dash: [2, 2]))
                            ForEach(d.median) { p in
                                LineMark(x: .value(L("chart.time"), p.date), y: .value("W", p.kW * 1000), series: .value("s", "m"))
                                    .foregroundStyle(T.text3).lineStyle(StrokeStyle(lineWidth: 1.2, dash: [3, 3]))
                            }
                            ForEach(d.today) { p in
                                AreaMark(x: .value(L("chart.time"), p.date), y: .value("W", p.kW * 1000))
                                    .foregroundStyle(LinearGradient(colors: [T.solar.opacity(0.4), .clear], startPoint: .top, endPoint: .bottom))
                                LineMark(x: .value(L("chart.time"), p.date), y: .value("W", p.kW * 1000), series: .value("s", "p"))
                                    .foregroundStyle(T.solar)
                            }
                        }
                        .chartXScale(domain: LocalDay.start(d.now)...LocalDay.end(d.now))
                        .chartXAxis { AxisMarks(values: .stride(by: .hour, count: 6)) { v in
                            AxisValueLabel { if let d = v.as(Date.self) { Text(Clock.hh(d)).foregroundStyle(T.text3) } }
                        } }
                        .chartYAxis { AxisMarks { _ in AxisGridLine().foregroundStyle(T.stroke); AxisValueLabel().foregroundStyle(T.text3) } }
                        .frame(height: 140)
                    }
                    .equatable()
                    .overlay { if detail.today.isEmpty { Text(L("panels.curve.none")).font(.caption).foregroundStyle(T.text3) } }
                    HStack(spacing: 12) {
                        Label(panel.label, systemImage: "line.diagonal").foregroundStyle(T.solar)
                        Label(L("panels.median"), systemImage: "line.diagonal").foregroundStyle(T.text3)
                    }
                    .font(.system(size: 10))
                }
                VStack(alignment: .leading, spacing: 8) {
                    CardTitle(text: L("panels.week"))
                    // Always the last 7 days with a fixed bar width; days without data keep their slot.
                    let week = Self.lastSevenDays(detail.daily)
                    SteadyChart(data: week) { week in
                        Chart(week, id: \.day) { d in
                            if let kWh = d.kWh {
                                BarMark(x: .value(L("history.period"), String(d.day.suffix(5))), y: .value("kWh", kWh), width: .fixed(18))
                                    .foregroundStyle(d.day == LocalDay.string(Date()) ? T.solarBright : T.solar).cornerRadius(3)
                                    .annotation(position: .top) { Text(kWh.fixed(1)).font(T.mono(8)).foregroundStyle(T.text3) }
                            } else {
                                // Placeholder: a low grey stub, so the day reads as "no data", not as 0 kWh.
                                BarMark(x: .value(L("history.period"), String(d.day.suffix(5))),
                                        y: .value("kWh", max(0.1, (week.compactMap(\.kWh).max() ?? 0) * 1.2) * 0.03), width: .fixed(18))
                                    .foregroundStyle(T.track).cornerRadius(2)
                                    .annotation(position: .top) { Text("—").font(T.mono(8)).foregroundStyle(T.text3) }
                            }
                        }
                        .chartYAxis(.hidden)
                        .chartYScale(domain: 0...max(0.1, (week.compactMap(\.kWh).max() ?? 0) * 1.2))
                        .chartXAxis { AxisMarks { _ in AxisValueLabel().foregroundStyle(T.text3) } }
                        .frame(height: 110)
                    }
                    .equatable()
                    .overlay { if detail.daily.isEmpty { Text(L("chart.empty")).font(.caption).foregroundStyle(T.text3) } }
                }
            }
            .padding(16)
        }
        .background(.ultraThinMaterial)
        .task(id: panel.id) { detail = await model.panelDetail(serial: panel.id) }
        .sheet(isPresented: $showOverlay) {
            PanelOverlaySheet(panel: panel, allSerials: summary.panels.map(\.id)).environment(model)
        }
    }

    func warning(_ title: String, _ detail: String, _ code: String, _ color: Color) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(color)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 12, weight: .semibold))
                Text(detail).font(.system(size: 11)).foregroundStyle(T.text2)
                Text(verbatim: code).font(T.mono(10)).foregroundStyle(T.text3)
            }
        }
        .padding(10).frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).fill(color.opacity(0.12)))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(color.opacity(0.35)))
    }

    struct WeekDay: Equatable { var day: String; var kWh: Double? }

    struct CurveData: Equatable { var median: [APIInverterPoint], today: [APIInverterPoint], now: Date }
    static func fiveMinutes(_ d: Date) -> Date { Date(timeIntervalSince1970: (d.timeIntervalSince1970 / 300).rounded(.down) * 300) }

    /// The 7 local days ending today, with the daily energy where there is any.
    static func lastSevenDays(_ daily: [APIPanelDay], now: Date = Date()) -> [WeekDay] {
        let byDay = Dictionary(daily.map { ($0.day, $0.kWh) }, uniquingKeysWith: { a, _ in a })
        let today = LocalDay.start(now)
        return (0..<7).reversed().map { back in
            let d = LocalDay.string(Calendar.current.date(byAdding: .day, value: -back, to: today)!)
            return WeekDay(day: d, kWh: byDay[d])
        }
    }

    /// The full serial (the user's own device, in their own app): selectable, with a copy button.
    func serialRow(_ serial: String) -> some View {
        GridRow(alignment: .firstTextBaseline) {
            Text(L("panels.serial")).font(.system(size: 11)).foregroundStyle(T.text2)
            HStack(spacing: 6) {
                // README screenshots show even the made-up serials masked.
                Text(ScreenshotDemo.isOn ? ConnectionTest.mask(serial) : serial).font(T.mono(11)).foregroundStyle(T.text).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(serial, forType: .string)
                } label: { Image(systemName: "doc.on.doc").font(.system(size: 10)) }
                .buttonStyle(.borderless).help(L("panels.serial.copy"))
            }
        }
    }

    @ViewBuilder func kv(_ k: String, _ v: String?, lastKnown: Bool = false) -> some View {
        GridRow {
            Text(k).font(.system(size: 11)).foregroundStyle(T.text2)
            HStack(spacing: 4) {
                Text(v ?? "—").font(T.mono(11)).foregroundStyle(lastKnown && !panel.isReporting ? T.text2 : T.text).textSelection(.enabled)
                if lastKnown, !panel.isReporting, v != nil {
                    Text(String(format: L("panels.lastReportAt"), Clock.hm(panel.lastReport))).font(.system(size: 9)).foregroundStyle(T.text3)
                }
            }
        }
    }
}

/// Capsule filter chip: "AR-03 西 · 12", filled when selected.
struct FilterChip: View {
    var title: String
    var count: Int
    var selected: Bool
    var action: () -> Void
    var body: some View {
        Toggle(isOn: Binding(get: { selected }, set: { _ in action() })) {
            Text(title) + Text(verbatim: "  \(count)").foregroundStyle(.secondary).monospacedDigit()
        }
        .toggleStyle(.button)
        .buttonBorderShape(.capsule)
        .controlSize(.small)
    }
}

/// Left-aligned wrapping row.
struct FlowLayout: Layout {
    var spacing: CGFloat = 6
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, rowH: CGFloat = 0, maxX: CGFloat = 0
        for v in subviews {
            let sz = v.sizeThatFits(.unspecified)
            if x > 0, x + sz.width > width { x = 0; y += rowH + spacing; rowH = 0 }
            x += sz.width + spacing; rowH = max(rowH, sz.height); maxX = max(maxX, x - spacing)
        }
        return CGSize(width: proposal.width ?? maxX, height: y + rowH)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowH: CGFloat = 0
        for v in subviews {
            let sz = v.sizeThatFits(.unspecified)
            if x > bounds.minX, x + sz.width > bounds.maxX { x = bounds.minX; y += rowH + spacing; rowH = 0 }
            v.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(sz))
            x += sz.width + spacing; rowH = max(rowH, sz.height)
        }
    }
}
