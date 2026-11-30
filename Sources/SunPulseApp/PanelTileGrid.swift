import SwiftUI
import SunPulseClient
import SunPulseKit

/// How the Panels page shows the roof: the 3D hologram or a grid of live tiles (remembered).
enum PanelDisplay: String, CaseIterable { case hologram, grid
    var title: String { LD("panels.display." + rawValue) }
    var icon: String { self == .hologram ? "cube.transparent" : "square.grid.3x3.fill" }
}

/// The switch at the head of either card.
struct PanelDisplaySwitch: View {
    @AppStorage("panels.display") private var display = PanelDisplay.hologram
    var compact = false
    var body: some View {
        CapsuleSegments(items: PanelDisplay.allCases.map { .init(value: $0, title: $0.title, icon: $0.icon) },
                        selection: $display, compact: compact)
    }
}

/// The Panels page's roof card in the chosen display.
struct PanelDisplayCard: View {
    @AppStorage("panels.display") private var display = PanelDisplay.hologram
    var body: some View {
        switch display {
        case .hologram: RoofHologramCard()
        case .grid: PanelTileGridCard()
        }
    }
}

extension AppModel {
    struct PanelArray { var key: String; var label: String; var facing: PanelOrientation.Facing?; var serials: [String] }

    /// Panels by array: the roof layout's arrays in their order (a panel's current array), then
    /// panel groups for panels without one, then the ungrouped. Labels as the group names.
    func panelArrays(_ panels: [PanelInfo]) -> [PanelArray] {
        let orient = Dictionary(orientations.map { ($0.serial, $0.array) }, uniquingKeysWith: { a, _ in a })
        let groups = Dictionary(panelGroups.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        var byKey: [String: [String]] = [:]
        for p in panels.sorted(by: { $0.label < $1.label }) {
            let key = orient[p.id].flatMap { $0.isEmpty ? nil : $0 } ?? p.groupID.flatMap { groups[$0] } ?? ""
            byKey[key, default: []].append(p.id)
        }
        let layoutOrder = roofLayout?.arrays.map(\.group) ?? []
        let keys = byKey.keys.sorted { a, b in
            let ia = layoutOrder.firstIndex(of: a) ?? (a.isEmpty ? Int.max : Int.max - 1)
            let ib = layoutOrder.firstIndex(of: b) ?? (b.isEmpty ? Int.max : Int.max - 1)
            return ia != ib ? ia < ib : a < b
        }
        return keys.map { k in
            PanelArray(key: k, label: k.isEmpty ? L("sankey.ungrouped") : (group(forArray: k)?.name ?? k),
                       facing: facing(ofArray: k), serials: byKey[k]!)
        }
    }
}

/// Every panel as a tile, grouped by array, like a CPU-core monitor: the chosen figure, a fill as
/// high as the share of the nameplate, the recent curve, temperature and today's energy.
/// Refreshes with every reading; a click opens the inspector.
struct PanelTileGridCard: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var scheme
    @AppStorage("panels.grid.metric") private var metric = Metric.power
    /// Today's per-panel curves (refreshed every 5 minutes), for the small line in each tile.
    @State private var curves: [String: [APIInverterPoint]] = [:]

    enum Metric: String, CaseIterable { case power, energy, temperature, relative
        var title: String { LD("panels.grid.metric." + rawValue) }
        var icon: String {
            switch self { case .power: "bolt.fill"; case .energy: "sun.max.fill"; case .temperature: "thermometer.medium"; case .relative: "percent" }
        }
    }

    var body: some View {
        let s = model.panelSummary
        let byID = Dictionary(s.panels.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let arrays = model.panelArrays(s.panels)
        VStack(alignment: .leading, spacing: 14) {
            header(s)
            if s.panels.isEmpty {
                Text(L("chart.empty")).font(.caption).foregroundStyle(T.text3).frame(maxWidth: .infinity, minHeight: 160)
            }
            ForEach(arrays, id: \.key) { a in
                let ps = a.serials.compactMap { byID[$0] }
                VStack(alignment: .leading, spacing: 7) {
                    HStack(spacing: 8) {
                        Circle().fill(a.facing.map { HoloPalette(dark: scheme == .dark).facing($0) } ?? T.text3).frame(width: 7, height: 7)
                        Text(a.label).font(T.mono(11, .semibold)).foregroundStyle(T.text)
                        Text(String(format: L("panels.grid.count"), ps.count)).font(.system(size: 10.5)).foregroundStyle(T.text3)
                        Text("\(Int((ps.filter(\.isReporting).reduce(0) { $0 + $1.inverter.acKW } * 1000).rounded())) W")
                            .font(T.mono(10.5)).foregroundStyle(T.text2)
                        Spacer()
                    }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 116), spacing: 8)], spacing: 8) {
                        ForEach(ps) { p in tile(p, s) }
                    }
                }
            }
            legend
        }
        .card()
        .task {
            while !Task.isCancelled {
                await loadCurves()
                try? await Task.sleep(nanoseconds: curves.isEmpty ? 3_000_000_000 : 300_000_000_000)
            }
        }
    }

    func header(_ s: PanelSummary) -> some View {
        let reporting = s.panels.filter(\.isReporting)
        let stats = HStack(spacing: 8) {
            StatTile(label: L("roof.stat.power"), value: reporting.isEmpty ? "—" : reporting.reduce(0) { $0 + $1.inverter.acKW }.fixed(2),
                     unit: "kW", color: T.solar)
            StatTile(label: L("roof.stat.today"), value: s.panels.reduce(0) { $0 + todayKWh($1) }.fixed(2), unit: "kWh", color: T.export)
            StatTile(label: L("panels.grid.online"), value: "\(reporting.count)", unit: "/ \(s.panels.count)", color: T.text)
        }
        let metrics = Metric.allCases.map { CapsuleSegments<Metric>.Item(value: $0, title: $0.title, icon: $0.icon) }
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) { PanelDisplaySwitch(); Spacer(minLength: 8); stats; CapsuleSegments(items: metrics, selection: $metric) }
            HStack(spacing: 10) { PanelDisplaySwitch(compact: true); Spacer(minLength: 8); stats; CapsuleSegments(items: metrics, selection: $metric, compact: true) }
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) { PanelDisplaySwitch(); Spacer(minLength: 8); stats }
                HStack { Spacer(); CapsuleSegments(items: metrics, selection: $metric) }
            }
        }
    }

    // MARK: Tile

    /// Today's counter, or 0 when the last report is from an earlier day.
    func todayKWh(_ p: PanelInfo) -> Double { p.lastReport >= LocalDay.start(Date()) ? (p.inverter.todayKWh ?? 0) : 0 }

    func color(_ p: PanelInfo, rel: Double?) -> Color {
        switch p.status {
        case .offline: return T.alert
        case .sleeping: return T.idle
        case .low: return T.alert
        case .producing:
            guard let rel else { return T.export }
            return rel < -0.25 ? T.alert : rel < -0.10 ? T.warn : T.export
        }
    }

    func figure(_ p: PanelInfo, rel: Double?) -> (String, String) {
        switch metric {
        case .power: return p.isReporting ? ("\(Int((p.inverter.acKW * 1000).rounded()))", "W") : ("—", "W")
        case .energy: return (todayKWh(p).fixed(2), "kWh")
        case .temperature: return (p.inverter.heatsinkC.map { $0.fixed(0) } ?? "—", "°C")
        case .relative:
            return (rel.map { $0.formatted(.percent.precision(.fractionLength(0)).sign(strategy: .always())) } ?? "—", "")
        }
    }

    func tile(_ p: PanelInfo, _ s: PanelSummary) -> some View {
        let rel = model.facingRelative(p, s)?.value
        let c = color(p, rel: rel)
        let share = p.isReporting ? min(1, max(0, p.inverter.acKW * 1000 / model.colorScaleW)) : 0
        let (value, unit) = figure(p, rel: rel)
        let selected = model.selectedPanel == p.id
        return Button { model.selectedPanel = selected ? nil : p.id } label: {
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(p.label).font(T.mono(11, .semibold)).foregroundStyle(T.text)
                    Spacer()
                    Circle().fill(c).frame(width: 6, height: 6)
                }
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    Text(value).font(T.number(20)).foregroundStyle(p.status == .offline ? T.text3 : T.text)
                        .contentTransition(.numericText()).lineLimit(1).minimumScaleFactor(0.6)
                    Text(unit).font(T.mono(9.5)).foregroundStyle(T.text3)
                }
                TileCurve(values: recent(p.id), color: c).frame(height: 16)
                HStack {
                    Text(p.inverter.heatsinkC.map { $0.fixed(0) + "°C" } ?? "—")
                    Spacer()
                    Text(p.status == .offline ? L("panels.grid.offline") : todayKWh(p).fixed(2) + " kWh")
                }
                .font(T.mono(9.5)).foregroundStyle(T.text2)
            }
            .padding(.horizontal, 9).padding(.vertical, 7)
            .background(alignment: .bottom) {
                GeometryReader { geo in
                    VStack(spacing: 0) {
                        Spacer(minLength: 0)
                        Rectangle().fill(c.opacity(scheme == .dark ? 0.22 : 0.16)).frame(height: geo.size.height * share)
                    }
                }
            }
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(T.surface))
            .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(selected ? T.text : c.opacity(0.45), lineWidth: selected ? 1.5 : 0.75))
            .contentShape(Rectangle())
            .animation(.easeOut(duration: 0.6), value: share)
        }
        .buttonStyle(.plain)
        .help(p.label + " · " + p.status.title)
        .accessibilityLabel(p.label + ", " + value + " " + unit + ", " + p.status.title)
    }

    /// The last hour of the panel's curve; after sunset (nothing in the last hour) the whole day.
    func recent(_ serial: String) -> [Double] {
        let pts = curves[serial] ?? []
        let cut = Date().addingTimeInterval(-3600)
        let hour = pts.filter { $0.date >= cut }.map { $0.kW }
        if hour.contains(where: { $0 > 0.001 }) { return hour }
        return pts.map(\.kW)
    }

    func loadCurves() async {
        let serials = model.panelSummary.panels.map(\.id)
        guard !serials.isEmpty else { return }
        let c = model.client(), start = LocalDay.start(Date()), end = Date().addingTimeInterval(60)
        let result = await withTaskGroup(of: (String, [APIInverterPoint]).self) { g in
            for s in serials { g.addTask { (s, (try? await c.inverterHistory(serial: s, from: start, to: end)) ?? []) } }
            var out: [String: [APIInverterPoint]] = [:]
            for await (s, p) in g { out[s] = p }
            return out
        }
        if !Task.isCancelled { curves = result }
    }

    var legend: some View {
        HStack(spacing: 14) {
            dot(T.export, L("panels.grid.legend.ok"))
            dot(T.warn, L("panels.grid.legend.low"))
            dot(T.alert, L("panels.grid.legend.bad"))
            dot(T.idle, L("panels.grid.legend.sleep"))
            Text(String(format: L("panels.grid.legend.fill"), Int(model.colorScaleW.rounded())))
                .foregroundStyle(T.text3)
            Spacer(minLength: 0)
        }
        .font(.system(size: 10))
    }

    func dot(_ c: Color, _ t: String) -> some View {
        HStack(spacing: 5) { RoundedRectangle(cornerRadius: 2).fill(c).frame(width: 9, height: 9); Text(t).foregroundStyle(T.text2) }
    }
}

/// A panel's curve from zero (so a flat line at the bottom is no output, not "steady").
struct TileCurve: View {
    var values: [Double]
    var color: Color
    var body: some View {
        Canvas { ctx, size in
            let hi = max(values.max() ?? 0, 0.01)
            guard values.count >= 2 else { return }
            var line = Path()
            for (i, v) in values.enumerated() {
                let p = CGPoint(x: size.width * CGFloat(i) / CGFloat(values.count - 1), y: (size.height - 2) * (1 - CGFloat(v / hi)) + 1)
                if i == 0 { line.move(to: p) } else { line.addLine(to: p) }
            }
            ctx.stroke(line, with: .color(color), style: StrokeStyle(lineWidth: 1.3, lineCap: .round, lineJoin: .round))
        }
    }
}
