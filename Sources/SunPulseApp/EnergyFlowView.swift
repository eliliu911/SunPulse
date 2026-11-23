import SwiftUI
import SunPulseClient

/// Solar / grid / home energy flow drawn with Canvas + TimelineView.
struct EnergyFlowView: View {
    var live: APILive?
    var ratedKW: Double
    var mini = false
    /// False while the window / popover is not visible: draw a still frame, no animation clock.
    var animate = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        // Nothing flowing (e.g. no data yet): draw once instead of animating.
        let active = (live?.pvKW ?? 0) > 0.005 || (live?.importKW ?? 0) > 0.005
        TimelineView(.animation(minimumInterval: 1 / 24, paused: reduceMotion || !active || !animate)) { ctx in
            Canvas { g, size in
                draw(g, size, time: reduceMotion || !animate ? 0 : ctx.date.timeIntervalSinceReferenceDate)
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

    func draw(_ g: GraphicsContext, _ size: CGSize, time: TimeInterval) {
        let p = Pal(scheme)
        let w = size.width, h = size.height
        let r = mini ? min(max(min(w, h) * 0.13, 14), 22) : min(max(min(w, h) * 0.12, 30), 50)
        let solarP = CGPoint(x: w * 0.5, y: h * 0.17 + (mini ? 2 : 0))
        let gridP = CGPoint(x: w * 0.15, y: h * (mini ? 0.66 : 0.6))
        let homeP = CGPoint(x: w * 0.85, y: h * (mini ? 0.66 : 0.6))
        let pv = max(0, live?.pvKW ?? 0)
        let net = live?.gridKW ?? 0
        let dir = NetDirection(net)
        let gridColor = dir == .importing ? p.importC : dir == .exporting ? p.export : p.idle

        let flows = [
            Flow(from: solarP, ctrl: CGPoint(x: w * 0.76, y: h * 0.22), to: homeP, kW: live?.solarToHomeKW ?? 0, c0: p.solar, c1: p.home),
            Flow(from: solarP, ctrl: CGPoint(x: w * 0.24, y: h * 0.22), to: gridP, kW: live?.exportKW ?? 0, c0: p.solar, c1: p.export),
            Flow(from: gridP, ctrl: CGPoint(x: w * 0.5, y: h * (mini ? 0.98 : 0.92)), to: homeP, kW: live?.importKW ?? 0, c0: p.importC, c1: p.home),
        ]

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
            } else {
                let count = min(22, 3 + Int(f.kW * 4))
                let speed = 0.12 + min(f.kW, 8) * 0.05
                let brightness = min(1, 0.55 + f.kW / 6)
                for i in 0..<count {
                    let phase = (time * speed + Double(i) / Double(count)).truncatingRemainder(dividingBy: 1)
                    for k in 0..<9 {
                        let ph = phase - Double(k) * 0.011
                        guard ph > 0 else { continue }
                        let t = t0 + (t1 - t0) * ph
                        let pt = point(f, t)
                        let fade = (1 - Double(k) / 9) * brightness
                        let rad = (mini ? 1.6 : 2.4) * (1 - Double(k) * 0.07)
                        let color = ph < 0.5 ? f.c0 : f.c1
                        if k == 0 && p.dark { // glow without an offscreen blur layer per particle
                            g.fill(Path(ellipseIn: CGRect(x: pt.x - rad * 3, y: pt.y - rad * 3, width: rad * 6, height: rad * 6)),
                                   with: .radialGradient(Gradient(colors: [color.opacity(0.55 * fade), .clear]),
                                                         center: pt, startRadius: 0, endRadius: rad * 3))
                        }
                        g.fill(Path(ellipseIn: CGRect(x: pt.x - rad, y: pt.y - rad, width: rad * 2, height: rad * 2)),
                               with: .color(color.opacity(fade)))
                    }
                }
            }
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
        drawNode(g, p, at: solarP, r: r, color: p.solar, intensity: pvFrac, symbol: "sun.max.fill",
                 label: L("series.solar"), value: live?.pvKW,
                 sub: pvFrac.percent + " · " + ratedKW.fixed(1) + " kW") { ctx in
            // progress arc + pulse
            if pvFrac > 0 {
                var arc = Path()
                arc.addArc(center: solarP, radius: r + 4, startAngle: .degrees(-90), endAngle: .degrees(-90 + 360 * pvFrac), clockwise: false)
                ctx.stroke(arc, with: .color(p.solar), style: StrokeStyle(lineWidth: mini ? 2 : 3, lineCap: .round))
                if time > 0 {
                    let ph = (time / 2.4).truncatingRemainder(dividingBy: 1)
                    let pr = r + 4 + ph * r * 0.6
                    ctx.stroke(Path(ellipseIn: CGRect(x: solarP.x - pr, y: solarP.y - pr, width: pr * 2, height: pr * 2)),
                               with: .color(p.solar.opacity(0.45 * (1 - ph))), lineWidth: 1.5)
                }
            }
        }
        let gridSub = dir == .importing ? L("flow.importing") : dir == .exporting ? L("flow.exporting") : L("flow.noExchange")
        drawNode(g, p, at: gridP, r: r, color: gridColor, intensity: min(1, abs(net) / max(ratedKW, 1)),
                 symbol: "bolt.horizontal.fill", label: L("series.grid"), value: live?.gridKW.map(abs), sub: gridSub) { _ in }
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
        var icon = g.resolve(Image(systemName: symbol))
        icon.shading = .color(color)
        g.draw(icon, in: CGRect(x: c.x - r * 0.42, y: c.y - r * 0.42, width: r * 0.84, height: r * 0.84))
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
