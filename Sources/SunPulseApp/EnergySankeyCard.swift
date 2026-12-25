import SwiftUI
import SunPulseClient
import SunPulseKit

/// Today's energy as a Sankey diagram: arrays (or every panel) → solar, solar → home / grid, and
/// grid → home. Solar is the production meter's figure; arrays and panels share it in proportion
/// to their own counters, so the columns add up.
struct EnergySankeyCard: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var scheme
    @AppStorage("overview.sankey.level") private var level = Level.arrays
    @State private var hover: CGPoint?
    var totals: APIEnergy

    enum Level: String, CaseIterable { case arrays, panels }

    struct Item { var id: String; var label: String; var color: Color }

    struct Model {
        var nodes: [Sankey.Node] = []
        var links: [Sankey.Link] = []
        var items: [String: Item] = [:]
        var lastColumn = 0
    }

    var body: some View {
        let m = build()
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                CardTitle(text: L("sankey.title"))
                Spacer()
                Picker("", selection: $level) {
                    Text(L("sankey.level.arrays")).tag(Level.arrays)
                    Text(L("sankey.level.panels")).tag(Level.panels)
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
            }
            Canvas { g, size in draw(g, size, m) }
                .frame(height: level == .panels ? 520 : 260)
                .onContinuousHover { phase in
                    if case .active(let p) = phase { hover = p } else { hover = nil }
                }
                .overlay {
                    if m.links.isEmpty { Text(L("chart.empty")).font(.caption).foregroundStyle(T.text3) }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(accessibilityText)
            Text(model.replayTime.map { String(format: L("sankey.note.replay"), Clock.hm($0)) } ?? L("sankey.note")).font(.system(size: 10)).foregroundStyle(T.text3)
                .fixedSize(horizontal: false, vertical: true)
        }
        .card()
    }

    var accessibilityText: String {
        [L("series.solar") + " " + totals.pvKWh.fixed(1) + " kWh",
         L("sankey.selfUse") + " " + max(0, totals.pvKWh - totals.exportedKWh).fixed(1) + " kWh",
         L("sankey.export") + " " + totals.exportedKWh.fixed(1) + " kWh",
         L("sankey.import") + " " + totals.importedKWh.fixed(1) + " kWh"].joined(separator: ", ")
    }

    // MARK: Data

    func build() -> Model {
        var m = Model()
        let holo = HoloPalette(dark: scheme == .dark)
        let today = LocalDay.start(Date())
        let pv = max(0, totals.pvKWh), export = min(max(0, totals.exportedKWh), pv)
        let panels = model.panelSummary.panels
        // Today's counter of panels that reported today (a stale counter is yesterday's); in the
        // replay what each panel had made by then.
        var energy = Dictionary(panels.map { p in (p.id, p.lastReport >= today ? (p.inverter.todayKWh ?? 0) : 0) },
                                uniquingKeysWith: { a, _ in a })
        if let time = model.replayTime { energy = Replay.panelEnergy(at: time, slots: model.todayPanelSlots, counters: energy) }
        let share = Dictionary(Sankey.apportion(pv, energy.map { ($0.key, $0.value) }), uniquingKeysWith: { a, _ in a })
        let byID = Dictionary(panels.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let groups = model.panelArrays(panels.filter { (share[$0.id] ?? 0) > 0 })
        let arrayKeys = groups.map(\.key)
        let arrays = Dictionary(groups.map { ($0.key, $0.serials.compactMap { byID[$0] }) }, uniquingKeysWith: { a, _ in a })
        let labels = Dictionary(groups.map { ($0.key, $0.label) }, uniquingKeysWith: { a, _ in a })
        func arrayLabel(_ key: String) -> String { labels[key] ?? key }
        func facingColor(_ key: String) -> Color { model.facing(ofArray: key).map { holo.facing($0) } ?? T.text3 }
        let base = level == .panels ? 1 : 0 // column of the arrays
        if level == .panels {
            for key in arrayKeys {
                for p in arrays[key]! {
                    let id = "p:" + p.id
                    m.nodes.append(.init(id, column: 0))
                    m.items[id] = Item(id: id, label: p.label, color: facingColor(key))
                    m.links.append(.init(id, "a:" + key, share[p.id] ?? 0))
                }
            }
        }
        for key in arrayKeys {
            let id = "a:" + key
            m.nodes.append(.init(id, column: base))
            m.items[id] = Item(id: id, label: arrayLabel(key), color: facingColor(key))
            m.links.append(.init(id, "pv", arrays[key]!.reduce(0) { $0 + (share[$1.id] ?? 0) }))
        }
        let mid = base + 1, last = base + 2
        m.lastColumn = last
        // Export above home: solar (top) feeds both, the grid (below) only home, so no band crosses.
        m.nodes += [.init("pv", column: mid), .init("grid", column: mid), .init("export", column: last), .init("home", column: last)]
        m.items["pv"] = Item(id: "pv", label: L("series.solar"), color: T.solar)
        m.items["grid"] = Item(id: "grid", label: L("sankey.import"), color: T.importC)
        m.items["home"] = Item(id: "home", label: L("series.home"), color: T.home)
        m.items["export"] = Item(id: "export", label: L("sankey.export"), color: T.export)
        m.links += [.init("pv", "home", pv - export), .init("pv", "export", export),
                    .init("grid", "home", max(0, totals.importedKWh))]
        return m
    }

    // MARK: Drawing

    static let labelRoom: CGFloat = 120

    func draw(_ g: GraphicsContext, _ size: CGSize, _ m: Model) {
        let pal = Pal(scheme)
        let panels = level == .panels
        let r = Sankey.layout(nodes: m.nodes, links: m.links, width: Double(size.width - Self.labelRoom),
                              height: Double(size.height), nodeWidth: 10, gap: 14,
                              columnGaps: panels ? [0: 2.5, 1: 8] : [0: 8])
        let hit = hitTest(r)
        func active(_ l: Sankey.PlacedLink) -> Bool {
            switch hit {
            case .link(let h): h.from == l.from && h.to == l.to
            case .node(let n): l.from == n.id || l.to == n.id
            case nil: false
            }
        }
        let anyHit = hit != nil
        // Ribbons
        for l in r.links {
            let c0 = m.items[l.from]?.color ?? T.text3, c1 = m.items[l.to]?.color ?? T.text3
            let on = active(l)
            let o = anyHit ? (on ? 0.62 : 0.12) : 0.34
            g.fill(ribbon(l), with: .linearGradient(Gradient(colors: [c0.opacity(o), c1.opacity(o)]),
                                                   startPoint: CGPoint(x: l.x0, y: 0), endPoint: CGPoint(x: l.x1, y: 0)))
        }
        // Nodes and labels
        for n in r.nodes {
            let item = m.items[n.id]
            let rect = CGRect(x: n.x, y: n.y, width: n.width, height: max(1, n.height))
            g.fill(Path(roundedRect: rect, cornerRadius: 2), with: .color(item?.color ?? T.text3))
            let small = n.column == 0 && panels
            guard !small || n.height >= 8 else { continue }
            let text = Text(item?.label ?? n.id).font(.system(size: small ? 9 : 11, weight: .medium)).foregroundColor(pal.text)
                + Text("  " + n.value.fixed(small ? 2 : 1) + " kWh").font(T.mono(small ? 9 : 10)).foregroundColor(pal.text2)
            let resolved = g.resolve(text)
            let ts = resolved.measure(in: CGSize(width: 300, height: 40))
            let at = CGPoint(x: rect.maxX + 6, y: n.midY)
            let chip = CGRect(x: at.x - 3, y: at.y - ts.height / 2 - 1, width: ts.width + 6, height: ts.height + 2)
            g.fill(Path(roundedRect: chip, cornerRadius: 3), with: .color(pal.chipFill.opacity(0.75)))
            g.draw(resolved, at: at, anchor: .leading)
        }
        // Tooltip for the hovered ribbon or node
        if let hit, let p = hover {
            let s = tooltip(hit, m)
            let t = g.resolve(Text(s).font(T.mono(11, .medium)).foregroundColor(pal.text))
            let ts = t.measure(in: CGSize(width: 400, height: 40))
            var box = CGRect(x: p.x + 12, y: p.y - ts.height - 14, width: ts.width + 14, height: ts.height + 8)
            if box.maxX > size.width { box.origin.x = p.x - box.width - 12 }
            if box.minY < 0 { box.origin.y = p.y + 14 }
            g.fill(Path(roundedRect: box, cornerRadius: 6), with: .color(pal.chipFill))
            g.stroke(Path(roundedRect: box, cornerRadius: 6), with: .color(pal.stroke), lineWidth: 1)
            g.draw(t, at: CGPoint(x: box.midX, y: box.midY))
        }
    }

    func ribbon(_ l: Sankey.PlacedLink) -> Path {
        let mx = (l.x0 + l.x1) / 2
        var p = Path()
        p.move(to: CGPoint(x: l.x0, y: l.y0))
        p.addCurve(to: CGPoint(x: l.x1, y: l.y1), control1: CGPoint(x: mx, y: l.y0), control2: CGPoint(x: mx, y: l.y1))
        p.addLine(to: CGPoint(x: l.x1, y: l.y1 + l.width))
        p.addCurve(to: CGPoint(x: l.x0, y: l.y0 + l.width), control1: CGPoint(x: mx, y: l.y1 + l.width), control2: CGPoint(x: mx, y: l.y0 + l.width))
        p.closeSubpath()
        return p
    }

    enum Hit { case node(Sankey.PlacedNode), link(Sankey.PlacedLink) }

    func hitTest(_ r: Sankey.Result) -> Hit? {
        guard let p = hover else { return nil }
        if let n = r.nodes.first(where: { CGRect(x: $0.x - 4, y: $0.y, width: $0.width + 8, height: max(4, $0.height)).contains(p) }) {
            return .node(n)
        }
        // Topmost ribbon under the pointer (drawn last = on top).
        return r.links.last(where: { ribbon($0).contains(p) }).map { .link($0) }
    }

    func tooltip(_ hit: Hit, _ m: Model) -> String {
        func name(_ id: String) -> String { m.items[id]?.label ?? id }
        switch hit {
        case .node(let n):
            return name(n.id) + " · " + n.value.fixed(2) + " kWh"
        case .link(let l):
            let from = m.links.filter { $0.from == l.from }.reduce(0) { $0 + max(0, $1.value) }
            let pct = from > 0 ? " (" + (l.value / from).percent + ")" : ""
            return name(l.from) + " → " + name(l.to) + " · " + l.value.fixed(2) + " kWh" + pct
        }
    }
}
