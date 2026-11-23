import SwiftUI
import SunPulseClient

/// Solar → Home, Solar → Grid (export), Grid → Home (import), with moving dots whose speed follows
/// the power. With Reduce Motion the dots are static arrows.
struct EnergyFlowView: View {
    var live: APILive?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { g in
            let w = g.size.width, h = g.size.height
            let solar = CGPoint(x: w * 0.5, y: h * 0.18)
            let gridP = CGPoint(x: w * 0.15, y: h * 0.78)
            let home = CGPoint(x: w * 0.85, y: h * 0.78)
            let flows: [(CGPoint, CGPoint, Double, Color)] = [
                (solar, home, live?.solarToHomeKW ?? 0, Palette.solar),
                (solar, gridP, live?.exportKW ?? 0, Palette.export),
                (gridP, home, live?.importKW ?? 0, Palette.grid),
            ]
            ZStack {
                ForEach(0..<flows.count, id: \.self) { i in
                    let f = flows[i]
                    Path { p in p.move(to: f.0); p.addLine(to: f.1) }
                        .stroke(f.3.opacity(f.2 > 0.005 ? 0.45 : 0.12), style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    if f.2 > 0.005 { FlowDots(from: f.0, to: f.1, kW: f.2, color: f.3, animate: !reduceMotion) }
                }
                node(at: solar, icon: "sun.max.fill", color: Palette.solar, title: L("series.solar"), value: live?.pvKW)
                node(at: gridP, icon: "bolt.horizontal.fill", color: Palette.grid, title: L("series.grid"),
                     value: live?.gridKW, subtitle: gridSubtitle)
                HomeNode(live: live).position(home)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilitySummary)
    }

    var gridSubtitle: String? {
        guard let g = live?.gridKW else { return nil }
        return g > 0.005 ? L("flow.importing") : g < -0.005 ? L("flow.exporting") : nil
    }

    func node(at p: CGPoint, icon: String, color: Color, title: String, value: Double?, subtitle: String? = nil) -> some View {
        VStack(spacing: 2) {
            Image(systemName: icon).font(.title2).foregroundStyle(color)
                .frame(width: 52, height: 52).background(color.opacity(0.15), in: Circle())
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value.map { abs($0).kW } ?? "—").font(.callout.weight(.semibold)).monospacedDigit()
            if let subtitle { Text(subtitle).font(.caption2).foregroundStyle(.secondary) }
        }
        .position(p)
    }

    var accessibilitySummary: String {
        [L("series.solar") + " " + (live?.pvKW.kW ?? "—"),
         L("series.home") + " " + (live?.loadKW?.kW ?? "—"),
         L("series.grid") + " " + (live?.gridKW?.kW ?? "—")].joined(separator: ", ")
    }
}

struct HomeNode: View {
    var live: APILive?

    var body: some View {
        let share = live.flatMap(EnergyRatios.solarShareNow) ?? 0
        VStack(spacing: 2) {
            ZStack {
                Circle().stroke(Palette.grid.opacity(0.5), lineWidth: 6)
                Circle().trim(from: 0, to: share).stroke(Palette.solar, style: StrokeStyle(lineWidth: 6, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Image(systemName: "house.fill").font(.title2).foregroundStyle(Palette.home)
            }
            .frame(width: 52, height: 52)
            Text(L("series.home")).font(.caption).foregroundStyle(.secondary)
            Text(live?.loadKW?.kW ?? "—").font(.callout.weight(.semibold)).monospacedDigit()
            Text(L("flow.solarShare") + " " + share.percent).font(.caption2).foregroundStyle(.secondary)
        }
    }
}

struct FlowDots: View {
    var from: CGPoint
    var to: CGPoint
    var kW: Double
    var color: Color
    var animate: Bool

    var body: some View {
        if animate {
            TimelineView(.animation) { ctx in
                let speed = 0.15 + min(kW, 8) * 0.08 // path lengths per second
                let phase = (ctx.date.timeIntervalSinceReferenceDate * speed).truncatingRemainder(dividingBy: 1)
                dots(phase: phase)
            }
        } else {
            Image(systemName: "chevron.right").font(.caption.weight(.bold)).foregroundStyle(color)
                .rotationEffect(.radians(atan2(to.y - from.y, to.x - from.x)))
                .position(point(0.5))
        }
    }

    func dots(phase: Double) -> some View {
        ZStack {
            ForEach(0..<4, id: \.self) { i in
                let t = (phase + Double(i) / 4).truncatingRemainder(dividingBy: 1)
                Circle().fill(color).frame(width: 7, height: 7).position(point(0.12 + 0.76 * t))
            }
        }
    }

    func point(_ t: Double) -> CGPoint {
        CGPoint(x: from.x + (to.x - from.x) * t, y: from.y + (to.y - from.y) * t)
    }
}
