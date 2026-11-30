import SwiftUI
import SunPulseClient
import SunPulseKit

/// Solar / grid / home energy flow. The static picture (nodes, lines, labels) is a Canvas redrawn
/// only when the data changes; the moving particles and the solar pulse are Core Animation layers
/// (`FlowParticles`), animated by the render server, so the app does no per-frame work.
struct EnergyFlowView: View {
    var live: APILive?
    var ratedKW: Double
    var mini = false
    /// False while the window / popover is not visible: draw a still frame, no animation clock.
    var animate = true
    /// Moon at night (no pulse, no progress arc), sunrise / sunset symbols in twilight.
    var phase: DayPhase = .day
    /// Replaces the solar caption at night, e.g. "夜间 · 日出 06:41".
    var nightCaption: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        // Nothing flowing (e.g. no data yet): draw once instead of animating.
        let moving = !reduceMotion
        Canvas { g, size in draw(g, size, time: moving ? 1 : 0) }
            .overlay {
                if moving {
                    GeometryReader { geo in
                        FlowParticles(spec: particleSpec(geo.size), running: animate)
                    }
                    .allowsHitTesting(false)
                }
            }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([L("series.solar") + " " + (live?.pvKW.kW ?? "—"),
                             L("series.home") + " " + (live?.loadKW?.kW ?? "—"),
                             L("series.grid") + " " + (live?.gridKW?.kW ?? "—")].joined(separator: ", "))
    }

    struct Flow {
        var from: CGPoint, ctrl: CGPoint, to: CGPoint
        var kW: Double
        var c0: Color, c1: Color
    }

    struct Geometry { var r: CGFloat; var solarP, gridP, homeP: CGPoint; var flows: [Flow] }

    func geometry(_ size: CGSize, _ p: Pal) -> Geometry {
        let w = size.width, h = size.height
        let r = mini ? min(max(min(w, h) * 0.13, 14), 22) : min(max(min(w, h) * 0.12, 30), 50)
        let solarP = CGPoint(x: w * 0.5, y: h * 0.17 + (mini ? 2 : 0))
        let gridP = CGPoint(x: w * 0.15, y: h * (mini ? 0.66 : 0.6))
        let homeP = CGPoint(x: w * 0.85, y: h * (mini ? 0.66 : 0.6))
        let f3 = live?.flows ?? (solarToHome: 0, solarToGrid: 0, gridToHome: 0)
        let flows = [
            Flow(from: solarP, ctrl: CGPoint(x: w * 0.76, y: h * 0.22), to: homeP, kW: f3.solarToHome, c0: p.solar, c1: p.home),
            Flow(from: solarP, ctrl: CGPoint(x: w * 0.24, y: h * 0.22), to: gridP, kW: f3.solarToGrid, c0: p.solar, c1: p.export),
            Flow(from: gridP, ctrl: CGPoint(x: w * 0.5, y: h * (mini ? 0.98 : 0.92)), to: homeP, kW: f3.gridToHome, c0: p.importC, c1: p.home),
        ]
        return Geometry(r: r, solarP: solarP, gridP: gridP, homeP: homeP, flows: flows)
    }

    /// What the Core Animation overlay draws; equal specs keep the running animations.
    func particleSpec(_ size: CGSize) -> FlowParticles.Spec {
        let p = Pal(scheme)
        let geo = geometry(size, p)
        let lanes = geo.flows.filter { $0.kW > 0.005 }.map { f -> FlowParticles.Lane in
            let (t0, t1) = trim(f, r: geo.r)
            let pts = (0...40).map { point(f, t0 + (t1 - t0) * Double($0) / 40) }
            return FlowParticles.Lane(points: pts, count: min(22, 3 + Int(f.kW * 4)),
                                      period: (1 / (0.12 + min(f.kW, 8) * 0.05) * 10).rounded() / 10,
                                      brightness: (min(1, 0.55 + f.kW / 6) * 10).rounded() / 10,
                                      c0: NSColor(f.c0), c1: NSColor(f.c1))
        }
        let pv = max(0, live?.flowPVKW ?? 0)
        let pulse = !phase.isNight && GaugeMath.fraction(pv, of: ratedKW) > 0
            ? FlowParticles.Pulse(center: geo.solarP, radius: geo.r + 4, grow: geo.r * 0.6, color: NSColor(p.solar)) : nil
        return FlowParticles.Spec(size: size, lanes: lanes, pulse: pulse, dot: mini ? 1.6 : 2.4, glow: p.dark)
    }

    func draw(_ g: GraphicsContext, _ size: CGSize, time: TimeInterval) {
        let p = Pal(scheme)
        let geo = geometry(size, p)
        let r = geo.r, solarP = geo.solarP, gridP = geo.gridP, homeP = geo.homeP, flows = geo.flows
        let pv = max(0, live?.flowPVKW ?? 0)
        let net = live?.gridKW ?? 0
        let dir = NetDirection(net)
        let gridColor = dir == .importing ? p.importC : dir == .exporting ? p.export : p.idle

        // Lines
        for f in flows {
            let (t0, t1) = trim(f, r: r)
            let path = curve(f, t0, t1)
            if f.kW > 0.005 {
                let shading = GraphicsContext.Shading.linearGradient(Gradient(colors: [f.c0, f.c1]), startPoint: f.from, endPoint: f.to)
                g.drawLayer { l in
                    l.addFilter(.blur(radius: mini ? 2 : 4))
                    l.opacity = p.dark ? 0.6 : 0.3
                    l.stroke(path, with: shading, lineWidth: mini ? 3 : 5)
                }
                var l2 = g; l2.opacity = 0.55
                l2.stroke(path, with: shading, style: StrokeStyle(lineWidth: mini ? 1.6 : 2.2, lineCap: .round))
            } else {
                var l2 = g; l2.opacity = 0.12
                l2.stroke(path, with: .color(p.text2), style: StrokeStyle(lineWidth: 1.4, lineCap: .round, dash: [4, 5]))
            }
        }

        // Particles or static arrows
        for f in flows where f.kW > 0.005 {
            let (t0, t1) = trim(f, r: r)
            if time == 0 {
                let t = (t0 + t1) / 2
                let pt = point(f, t), tan = tangent(f, t)
                let a = atan2(tan.y, tan.x)
                var tri = Path()
                tri.move(to: CGPoint(x: 6, y: 0)); tri.addLine(to: CGPoint(x: -4, y: -4.5)); tri.addLine(to: CGPoint(x: -4, y: 4.5)); tri.closeSubpath()
                g.fill(tri.applying(CGAffineTransform(rotationAngle: a)).applying(CGAffineTransform(translationX: pt.x, y: pt.y)),
                       with: .color(f.c1))
            }
            // Moving particles: FlowParticles overlay.
        }

        // kW chips at curve midpoints
        if !mini {
            for f in flows where f.kW > 0.005 {
                let mid = point(f, 0.5)
                let text = g.resolve(Text(f.kW.fixed(2) + " kW").font(T.mono(10, .medium)).foregroundColor(p.text))
                let ts = text.measure(in: CGSize(width: 200, height: 40))
                let rect = CGRect(x: mid.x - ts.width / 2 - 6, y: mid.y - ts.height / 2 - 3, width: ts.width + 12, height: ts.height + 6)
                g.fill(Path(roundedRect: rect, cornerRadius: rect.height / 2), with: .color(p.chipFill))
                g.stroke(Path(roundedRect: rect, cornerRadius: rect.height / 2), with: .color(p.stroke), lineWidth: 1)
                g.draw(text, at: mid)
            }
        }

        // Nodes
        let pvFrac = GaugeMath.fraction(pv, of: ratedKW)
        let night = phase.isNight
        drawNode(g, p, at: solarP, r: r, color: night ? p.moon : p.solar, intensity: night ? 0 : pvFrac,
                 symbol: phase.symbol, label: L("series.solar"), value: live?.flowPVKW,
                 sub: night ? (nightCaption ?? L("flow.night")) : pvFrac.percent + " · " + SiteSettings.formatKW(ratedKW) + " kW") { ctx in
            if night {
                // dim thin ring instead of the pulse and the progress arc
                ctx.stroke(Path(ellipseIn: CGRect(x: solarP.x - r - 4, y: solarP.y - r - 4, width: (r + 4) * 2, height: (r + 4) * 2)),
                           with: .color(p.moon.opacity(0.28)), lineWidth: 1)
                return
            }
            // progress arc (the pulse ring is in FlowParticles)
            if pvFrac > 0 {
                var arc = Path()
                arc.addArc(center: solarP, radius: r + 4, startAngle: .degrees(-90), endAngle: .degrees(-90 + 360 * pvFrac), clockwise: false)
                ctx.stroke(arc, with: .color(p.solar), style: StrokeStyle(lineWidth: mini ? 2 : 3, lineCap: .round))
            }
        }
        let gridSub = dir == .importing ? L("flow.importing") : dir == .exporting ? L("flow.exporting") : L("flow.noExchange")
        drawNode(g, p, at: gridP, r: r, color: gridColor, intensity: min(1, abs(net) / max(ratedKW, 1)),
                 symbol: GridIcon.symbol, label: L("series.grid"), value: live?.gridKW.map(abs), sub: gridSub) { _ in }
        let share = live.flatMap(EnergyRatios.solarShareNow) ?? 0
        let load = live?.loadKW ?? 0
        drawNode(g, p, at: homeP, r: r, color: p.home, intensity: min(1, load / max(ratedKW, 1)), symbol: "house.fill",
                 label: L("series.home"), value: live?.loadKW, sub: L("flow.solarShare") + " " + share.percent) { ctx in
            guard load > 0 else { return }
            let rr = r + 4
            var a1 = Path()
            a1.addArc(center: homeP, radius: rr, startAngle: .degrees(-90), endAngle: .degrees(-90 + 360 * share), clockwise: false)
            var a2 = Path()
            a2.addArc(center: homeP, radius: rr, startAngle: .degrees(-90 + 360 * share), endAngle: .degrees(270), clockwise: false)
            if share > 0 { ctx.stroke(a1, with: .color(p.solar), style: StrokeStyle(lineWidth: mini ? 2 : 3, lineCap: .butt)) }
            if share < 1 { ctx.stroke(a2, with: .color(p.importC), style: StrokeStyle(lineWidth: mini ? 2 : 3, lineCap: .butt)) }
        }
    }

    func drawNode(_ g: GraphicsContext, _ p: Pal, at c: CGPoint, r: CGFloat, color: Color, intensity: Double,
                  symbol: String, label: String, value: Double?, sub: String, extra: (GraphicsContext) -> Void) {
        let glowR = r * (1.6 + intensity)
        g.fill(Path(ellipseIn: CGRect(x: c.x - glowR, y: c.y - glowR, width: glowR * 2, height: glowR * 2)),
               with: .radialGradient(Gradient(colors: [color.opacity((p.dark ? 0.30 : 0.16) * (0.35 + intensity)), .clear]),
                                     center: c, startRadius: r * 0.6, endRadius: glowR))
        let circle = Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2))
        g.fill(circle, with: .color(p.nodeFill))
        g.stroke(circle, with: .color(color.opacity(0.55)), lineWidth: 1)
        extra(g)
        let iconRect = CGRect(x: c.x - r * 0.42, y: c.y - r * 0.42, width: r * 0.84, height: r * 0.84)
        if symbol == GridIcon.symbol {
            let pr = iconRect.insetBy(dx: r * 0.04, dy: r * 0.04)
            g.stroke(PylonShape().path(in: pr), with: .color(color), style: PylonShape.style(pr.width))
        } else {
            var icon = g.resolve(Image(systemName: symbol))
            icon.shading = .color(color)
            g.draw(icon, in: iconRect)
        }
        if mini {
            g.draw(Text(value.map { $0.fixed(2) } ?? "—").font(T.number(11)).foregroundColor(p.text),
                   at: CGPoint(x: c.x, y: c.y + r + 4), anchor: .top)
            return
        }
        var y = c.y + r + 8
        let l = g.resolve(Text(label.uppercased(with: .current)).font(.system(size: 10, weight: .semibold)).tracking(1.4).foregroundColor(p.text2))
        g.draw(l, at: CGPoint(x: c.x, y: y), anchor: .top); y += 14
        let v = g.resolve(Text(value.map { $0.fixed(2) } ?? "—").font(T.number(20)).foregroundColor(p.text)
                          + Text(" kW").font(.system(size: 10, weight: .medium)).foregroundColor(p.text2))
        g.draw(v, at: CGPoint(x: c.x, y: y), anchor: .top); y += 25
        g.draw(Text(sub).font(T.mono(10)).foregroundColor(p.text2), at: CGPoint(x: c.x, y: y), anchor: .top)
    }

    // Quadratic Bézier helpers
    func point(_ f: Flow, _ t: Double) -> CGPoint {
        let u = 1 - t
        return CGPoint(x: u * u * f.from.x + 2 * u * t * f.ctrl.x + t * t * f.to.x,
                       y: u * u * f.from.y + 2 * u * t * f.ctrl.y + t * t * f.to.y)
    }
    func tangent(_ f: Flow, _ t: Double) -> CGPoint {
        CGPoint(x: 2 * (1 - t) * (f.ctrl.x - f.from.x) + 2 * t * (f.to.x - f.ctrl.x),
                y: 2 * (1 - t) * (f.ctrl.y - f.from.y) + 2 * t * (f.to.y - f.ctrl.y))
    }
    func trim(_ f: Flow, r: CGFloat) -> (Double, Double) {
        let len = hypot(f.to.x - f.from.x, f.to.y - f.from.y) * 1.15
        let off = min(0.35, Double((r + 8) / max(len, 1)))
        return (off, 1 - off)
    }
    func curve(_ f: Flow, _ t0: Double, _ t1: Double) -> Path {
        var path = Path()
        path.move(to: point(f, t0))
        for i in 1...40 { path.addLine(to: point(f, t0 + (t1 - t0) * Double(i) / 40)) }
        return path
    }
}
