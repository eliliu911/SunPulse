import SwiftUI
import SunPulseClient
import SunPulseKit

// Overview heatmap as a plan of the roof: north up, orthographic, each panel drawn where its slot is
// on the layout (turned by the house rotation). No 3D, no animation — the Panels page has the hologram.

extension AppModel {
    /// Reporting panels per facing: count and median kW (from the roof layout; empty without one).
    func facingStats(_ s: PanelSummary) -> [PanelOrientation.Facing: (count: Int, reporting: Int, medianKW: Double?, todayKWh: Double)] {
        let facings = panelFacings
        var out: [PanelOrientation.Facing: (count: Int, reporting: Int, medianKW: Double?, todayKWh: Double)] = [:]
        for f in PanelOrientation.Facing.allCases {
            let ps = s.panels.filter { facings[$0.id] == f }
            guard !ps.isEmpty else { continue }
            let kW = ps.filter(\.isReporting).map(\.inverter.acKW)
            out[f] = (ps.count, kW.count, PanelAnalysis.median(kW), ps.reduce(0) { $0 + ($1.inverter.todayKWh ?? 0) })
        }
        return out
    }

    /// Output relative to the median of the same facing (at least 3 reporting, as for "low output").
    /// Without a roof layout: relative to the whole array, as reported. nil = not compared.
    func facingRelative(_ p: PanelInfo, _ s: PanelSummary) -> (value: Double, sameFacing: Bool)? {
        let facings = panelFacings
        guard !facings.isEmpty else { return p.relative.map { ($0, false) } }
        guard p.isReporting, let f = facings[p.id], let st = facingStats(s)[f],
              st.reporting >= PanelAnalysis.minFacingPeers,
              let r = PanelAnalysis.relativeToMedian(p.inverter.acKW, median: st.medianKW) else { return nil }
        return (r, true)
    }
}

/// Plan geometry of the placed panels, in world metres (x east, y north) after the house rotation.
struct RoofPlan {
    struct Panel { var serial: String; var array: String; var center: CGPoint; var size: CGSize }
    struct ArrayLabel { var name: String; var facing: PanelOrientation.Facing; var at: CGPoint }
    var panels: [Panel] = []
    var outline: [CGPoint] = []
    var ridges: [(CGPoint, CGPoint)] = []
    var labels: [ArrayLabel] = []
    var bounds: CGRect = .zero
    var rotation: Double = 0

    init(layout: RoofLayout, orientations: [PanelOrientation], azimuthOffset: Double) {
        let geo = RoofGeometry(layout: layout, orientations: orientations, azimuthOffset: azimuthOffset)
        rotation = azimuthOffset
        func p(_ v: V3) -> CGPoint { CGPoint(x: v.x, y: v.y) }
        outline = geo.outline.map(p)
        ridges = geo.ridges.map { (p($0.0), p($0.1)) }
        for g in geo.panels {
            let eastWest = g.facing == .east || g.facing == .west // long side along x before turning
            panels.append(Panel(serial: g.serial, array: g.array, center: p(g.center),
                                size: eastWest ? CGSize(width: layout.panelLength, height: layout.panelWidth)
                                               : CGSize(width: layout.panelWidth, height: layout.panelLength)))
        }
        // Each array's label sits just past its downslope edge (where the panels face).
        for arr in layout.arrays {
            guard let facing = geo.arrayFacing[arr.group], let c = geo.arrayCenters[arr.group] else { continue }
            let az = (arr.azimuth + azimuthOffset) * .pi / 180
            let f = CGPoint(x: sin(az), y: cos(az))
            let corners = geo.panels.filter { $0.array == arr.group }.flatMap(\.corners)
            let reach = corners.map { ($0.x - c.x) * f.x + ($0.y - c.y) * f.y }.max() ?? 1
            labels.append(ArrayLabel(name: arr.group, facing: facing,
                                     at: CGPoint(x: c.x + f.x * (reach + 0.25), y: c.y + f.y * (reach + 0.45))))
        }
        // Room for the label text: about 2 m across at the usual scale.
        var pts = outline + labels.flatMap { l -> [CGPoint] in
            switch l.facing {
            case .west: [l.at, CGPoint(x: l.at.x - 2.2, y: l.at.y)]
            case .east: [l.at, CGPoint(x: l.at.x + 2.2, y: l.at.y)]
            default: [CGPoint(x: l.at.x - 1.1, y: l.at.y), CGPoint(x: l.at.x + 1.1, y: l.at.y)]
            }
        }
        for q in panels { pts += [CGPoint(x: q.center.x - 1, y: q.center.y - 1), CGPoint(x: q.center.x + 1, y: q.center.y + 1)] }
        if let minX = pts.map(\.x).min(), let maxX = pts.map(\.x).max(), let minY = pts.map(\.y).min(), let maxY = pts.map(\.y).max() {
            bounds = CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY).insetBy(dx: -0.5, dy: -0.4)
        }
    }

    var aspect: CGFloat { bounds.height > 0 ? bounds.width / bounds.height : 1 }
}

/// The plan itself: roof outline and ridges faint, panels coloured by power (or today's energy at night).
struct PanelTopView: View {
    var plan: RoofPlan
    var summary: PanelSummary
    var scaleW: Double = AppModel.defaultNameplateW
    var selected: String?
    var onTap: (PanelInfo) -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        GeometryReader { geo in
            let s = min(geo.size.width / plan.bounds.width, geo.size.height / plan.bounds.height)
            let ox = (geo.size.width - plan.bounds.width * s) / 2, oy = (geo.size.height - plan.bounds.height * s) / 2
            let toScreen = { (p: CGPoint) in CGPoint(x: ox + (p.x - plan.bounds.minX) * s, y: oy + (plan.bounds.maxY - p.y) * s) }
            let byID = Dictionary(summary.panels.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            ZStack(alignment: .topLeading) {
                Canvas { ctx, _ in
                    let stroke = T.text3.opacity(scheme == .dark ? 0.35 : 0.3)
                    if plan.outline.count > 2 {
                        var path = Path(); path.addLines(plan.outline.map(toScreen)); path.closeSubpath()
                        ctx.fill(path, with: .color(T.text3.opacity(scheme == .dark ? 0.05 : 0.04)))
                        ctx.stroke(path, with: .color(stroke), lineWidth: 1)
                    }
                    for (a, b) in plan.ridges {
                        var path = Path(); path.move(to: toScreen(a)); path.addLine(to: toScreen(b))
                        ctx.stroke(path, with: .color(stroke), style: StrokeStyle(lineWidth: 0.8, dash: [3, 3]))
                    }
                }
                ForEach(plan.panels, id: \.serial) { q in
                    panel(q, info: byID[q.serial], scale: s).position(toScreen(q.center))
                }
                ForEach(plan.labels, id: \.name) { l in
                    // East / west labels grow away from their array; north / south ones are centred.
                    let side: CGFloat = l.facing == .west ? -1 : l.facing == .east ? 1 : 0
                    let at = toScreen(l.at)
                    Text(l.name + " · " + l.facing.title)
                        .font(T.mono(max(8, min(10, s * 0.16)), .medium)).foregroundStyle(T.text3)
                        .fixedSize()
                        .frame(width: 140, alignment: side < 0 ? .trailing : side > 0 ? .leading : .center)
                        .position(x: at.x + side * 70, y: at.y)
                }
                compass.padding(4).frame(maxWidth: .infinity, alignment: .topTrailing)
            }
        }
    }

    var compass: some View {
        VStack(spacing: 0) {
            Image(systemName: "arrowtriangle.up.fill").font(.system(size: 7))
            Text("N").font(T.mono(9, .semibold))
        }
        .foregroundStyle(T.text3)
        .rotationEffect(.degrees(0)) // north is always up
        .accessibilityLabel(L("orientation.N"))
    }

    func panel(_ q: RoofPlan.Panel, info p: PanelInfo?, scale s: CGFloat) -> some View {
        let byEnergy = summary.isSleeping
        let kWh = p?.inverter.todayKWh ?? 0
        let w = (p?.isReporting ?? false) ? (p?.inverter.acKW ?? 0) * 1000 : 0
        let f = p == nil ? 0 : byEnergy ? kWh / max(summary.maxTodayKWh, 0.001) : w / scaleW
        let fill = Heat.color(f, dark: scheme == .dark)
        let caption = p == nil ? "—" : byEnergy ? kWh.fixed(kWh < 10 ? 2 : 1) : (p!.isReporting ? "\(Int(w.rounded()))" : "—")
        let size = CGSize(width: q.size.width * s - 1.5, height: q.size.height * s - 1.5)
        let short = min(size.width, size.height)
        let font = max(7, min(11, short * 0.2))
        let isSel = p != nil && selected == p?.id
        let landscape = size.width > size.height
        let text = f > 0.38 ? Color.black.opacity(0.75) : T.text.opacity(0.85)
        let dot: Color? = p.flatMap { $0.status == .low || $0.status == .offline ? $0.status.color : nil }
        // Worked out before the view: inside it, the type checker sometimes gave up on these.
        let figure: String = p.map { byEnergy ? kWh.fixed(2) + " kWh" : $0.wattsText + " W" } ?? ""
        let words: [String] = p.map { [$0.label, figure, $0.status.title] } ?? []
        let border: Color = isSel ? T.home : T.stroke
        let borderWidth: CGFloat = isSel ? 2 : 0.8
        let glow: Color = fill.opacity(scheme == .dark && f > 0.2 ? 0.35 : 0)
        return Button { if let p { onTap(p) } } label: {
            PlanTile(fill: fill, label: p?.label ?? "", caption: short >= 26 ? caption : nil, font: font, text: text,
                     landscape: landscape, textRotation: -plan.rotation, dot: dot)
                .frame(width: size.width, height: size.height)
                .overlay(RoundedRectangle(cornerRadius: 2).strokeBorder(border, lineWidth: borderWidth))
                .shadow(color: glow, radius: 4)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .rotationEffect(.degrees(plan.rotation))
        .help(words.joined(separator: " · "))
        .accessibilityLabel(words.joined(separator: ", "))
    }
}

/// One module on the plan: fill, cell lines, label and figure, attention dot.
struct PlanTile: View {
    var fill: Color
    var label: String
    var caption: String?
    var font: CGFloat
    var text: Color
    var landscape: Bool
    var textRotation: Double
    var dot: Color?

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 2).fill(fill)
            Canvas { ctx, sz in ctx.stroke(cells(sz), with: .color(Color.black.opacity(0.12)), lineWidth: 0.5) }
            VStack(spacing: 0) {
                Text(label).font(T.mono(font, .semibold))
                if let caption { Text(caption).font(T.mono(font)) }
            }
            .foregroundStyle(text)
            .rotationEffect(.degrees(textRotation)) // text stays level
            if let dot {
                Circle().fill(dot).frame(width: 6, height: 6).shadow(color: dot, radius: 3)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing).padding(2)
            }
        }
    }

    /// Cells: 6 along the long side, 3 across (as on the module).
    func cells(_ sz: CGSize) -> Path {
        var path = Path()
        func line(_ a: CGPoint, _ b: CGPoint) { path.move(to: a); path.addLine(to: b) }
        for k in 1..<6 {
            let t = CGFloat(k) / 6
            if landscape { line(CGPoint(x: sz.width * t, y: 0), CGPoint(x: sz.width * t, y: sz.height)) }
            else { line(CGPoint(x: 0, y: sz.height * t), CGPoint(x: sz.width, y: sz.height * t)) }
        }
        for k in 1..<3 {
            let t = CGFloat(k) / 3
            if landscape { line(CGPoint(x: 0, y: sz.height * t), CGPoint(x: sz.width, y: sz.height * t)) }
            else { line(CGPoint(x: sz.width * t, y: 0), CGPoint(x: sz.width * t, y: sz.height)) }
        }
        return path
    }
}

/// Right-hand column next to the plan: one line per facing, then the legend.
struct FacingSummaryList: View {
    @Environment(AppModel.self) private var model
    var summary: PanelSummary

    var body: some View {
        let stats = model.facingStats(summary)
        VStack(alignment: .leading, spacing: 10) {
            ForEach(PanelOrientation.Facing.allCases, id: \.rawValue) { f in
                if let st = stats[f] {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(String(format: L("panels.top.facingRow"), f.title, st.count))
                            .font(.system(size: 12, weight: .semibold)).foregroundStyle(T.text)
                        Text(detail(st)).font(T.mono(10)).foregroundStyle(T.text2)
                        if !summary.isSleeping && st.count < PanelAnalysis.minFacingPeers {
                            Text(L("panels.top.notJudged")).font(.system(size: 10)).foregroundStyle(T.text3)
                        }
                    }
                }
            }
            Text(L("panels.top.lowRule")).font(.system(size: 10)).foregroundStyle(T.text3).fixedSize(horizontal: false, vertical: true)
        }
    }

    func detail(_ st: (count: Int, reporting: Int, medianKW: Double?, todayKWh: Double)) -> String {
        if summary.isSleeping || st.reporting == 0 { return String(format: L("panels.top.today"), st.todayKWh.fixed(2)) }
        return String(format: L("panels.top.median"), ((st.medianKW ?? 0) * 1000).fixed(0))
    }
}
