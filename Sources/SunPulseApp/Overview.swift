import Charts
import SwiftUI
import SunPulseClient
import SunPulseKit

struct OverviewPage: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let s = model.snapshot
        Page(header: header) {
            if Self.heatmapFirst { PanelHeatmapCard(compact: true) }
            LocationPrompt()
            TimelineCard()
            KPIRow(snapshot: s)
            Columns(spacing: 14) {
                EnergyFlowCard(live: s.live)
            } right: {
                EfficiencyCard(totals: s.totals, live: s.live)
            }
            Columns(spacing: 14) {
                HourlyEnergyCard(hours: s.hours, time: s.time, gaps: model.todayGaps,
                                 dataFrom: model.today?.dataFrom.map { Date(timeIntervalSince1970: TimeInterval($0)) })
            } right: {
                PowerTodayCard(time: s.time)
            }
            EnergySankeyCard(totals: s.totals)
            if !Self.heatmapFirst { PanelHeatmapCard(compact: true) }
        }
    }

    /// Dev builds: `-SunPulseHeatmapFirst YES` puts the heatmap card on top (for screenshots).
    static var heatmapFirst: Bool {
        #if DEBUG || SUNPULSE_DEV
        UserDefaults.standard.bool(forKey: "SunPulseHeatmapFirst")
        #else
        false
        #endif
    }

    var header: String {
        Date().formatted(.site.year().month(.wide).day().weekday(.wide)) + " · " + L("overview.pvOnly")
            + " · " + String(format: model.ratedIsEstimate ? L("overview.rated.estimate") : L("overview.rated"),
                            SiteSettings.formatKW(model.ratedKW))
    }
}

/// Two columns (left : right = ratio : 1) when wide enough, otherwise stacked.
struct Columns<L: View, R: View>: View {
    var spacing: CGFloat = 14
    var ratio: CGFloat = 1.55
    @ViewBuilder var left: L
    @ViewBuilder var right: R
    var body: some View {
        RatioColumns(spacing: spacing, ratio: ratio) { left; right }
    }
}

struct RatioColumns: Layout {
    var spacing: CGFloat
    var ratio: CGFloat
    var minTwoColumn: CGFloat = 900

    func widths(_ total: CGFloat) -> (CGFloat, CGFloat)? {
        guard total >= minTwoColumn else { return nil }
        let r = (total - spacing) / (ratio + 1)
        return (r * ratio, r)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let w = proposal.width ?? 1000
        guard subviews.count == 2 else { return .zero }
        if let (a, b) = widths(w) {
            let h = max(subviews[0].sizeThatFits(.init(width: a, height: nil)).height,
                        subviews[1].sizeThatFits(.init(width: b, height: nil)).height)
            return CGSize(width: w, height: h)
        }
        let h = subviews.map { $0.sizeThatFits(.init(width: w, height: nil)).height }.reduce(0, +) + spacing
        return CGSize(width: w, height: h)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 2 else { return }
        if let (a, b) = widths(bounds.width) {
            let h = bounds.height
            subviews[0].place(at: bounds.origin, proposal: .init(width: a, height: h))
            subviews[1].place(at: CGPoint(x: bounds.minX + a + spacing, y: bounds.minY), proposal: .init(width: b, height: h))
        } else {
            let h0 = subviews[0].sizeThatFits(.init(width: bounds.width, height: nil)).height
            subviews[0].place(at: bounds.origin, proposal: .init(width: bounds.width, height: nil))
            subviews[1].place(at: CGPoint(x: bounds.minX, y: bounds.minY + h0 + spacing), proposal: .init(width: bounds.width, height: nil))
        }
    }
}

// MARK: - Timeline

struct TimelineCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 18) {
            VStack(alignment: .leading, spacing: 4) {
                TimelineView(.animation(minimumInterval: 1, paused: !model.animating)) { ctx in
                    Text(Clock.hms(model.replayTime ?? ctx.date))
                        .font(T.mono(26, .medium)).foregroundStyle(model.isLive ? T.text : T.warn)
                        .contentTransition(.numericText())
                }
                Text(model.isLive ? L("timeline.localTime") : L("timeline.replaying"))
                    .font(.system(size: 10, weight: .medium)).foregroundStyle(T.text3)
            }
            .frame(width: 150, alignment: .leading)

            Button { model.togglePlay() } label: {
                Image(systemName: model.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 13, weight: .bold))
                    .frame(width: 22, height: 22)
            }
            .transportButton(tint: T.solar)
            .controlSize(.large)
            .help(L("timeline.play"))

            SunArc()
                .frame(height: 64)

            VStack(alignment: .trailing, spacing: 8) {
                StatusChip()
                if !model.isLive {
                    Button(L("timeline.backToNow")) { model.backToLive() }
                        .nativeButton().controlSize(.small)
                }
            }
            .frame(minWidth: 140, alignment: .trailing)
        }
        .card(padding: 14)
    }
}

/// Day axis 00:00–24:00 with the sun's arc between sunrise and sunset; drag to replay.
struct SunArc: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        GeometryReader { geo in
            let start = LocalDay.start(Date())
            let dayLength = LocalDay.end(start).timeIntervalSince(start) // 23–25 h on a DST change
            let w = geo.size.width, h = geo.size.height
            let x: (Date) -> CGFloat = { CGFloat($0.timeIntervalSince(start) / dayLength) * w }
            let win = model.sunWindow
            TimelineView(.periodic(from: .now, by: 30)) { ctx in
                Canvas { g, _ in
                    let p = Pal(scheme)
                    let base = h - 14
                    var axis = Path(); axis.move(to: CGPoint(x: 0, y: base)); axis.addLine(to: CGPoint(x: w, y: base))
                    g.stroke(axis, with: .color(p.stroke), lineWidth: 1)
                    for hr in stride(from: 0, through: 24, by: 3) {
                        let xx = w * CGFloat(hr) / 24
                        var t = Path(); t.move(to: CGPoint(x: xx, y: base)); t.addLine(to: CGPoint(x: xx, y: base + 3))
                        g.stroke(t, with: .color(p.text2.opacity(0.5)), lineWidth: 1)
                        g.draw(Text(String(format: "%02d", hr)).font(T.mono(9)).foregroundColor(p.text2.opacity(0.8)),
                               at: CGPoint(x: min(max(xx, 7), w - 7), y: base + 9))
                    }
                    let x0 = x(win.rise), x1 = x(win.set), top: CGFloat = 6
                    func arcPt(_ f: CGFloat) -> CGPoint { CGPoint(x: x0 + (x1 - x0) * f, y: base - (base - top) * sin(.pi * f)) }
                    var arc = Path(); arc.move(to: arcPt(0))
                    for i in 1...60 { arc.addLine(to: arcPt(CGFloat(i) / 60)) }
                    g.stroke(arc, with: .color(p.solar.opacity(0.35)), style: StrokeStyle(lineWidth: 1.4, dash: win.estimated ? [3, 4] : []))
                    let now = ctx.date
                    let sel = model.replayTime ?? now
                    // elapsed part of the arc
                    let fNow = max(0, min(1, (x(sel) - x0) / max(x1 - x0, 1)))
                    if fNow > 0 {
                        var done = Path(); done.move(to: arcPt(0))
                        for i in 1...60 { let f = fNow * CGFloat(i) / 60; done.addLine(to: arcPt(f)) }
                        g.stroke(done, with: .linearGradient(Gradient(colors: [p.solar.opacity(0.4), p.solarBright]),
                                                             startPoint: arcPt(0), endPoint: arcPt(fNow)), lineWidth: 2.2)
                    }
                    // future shading
                    g.fill(Path(CGRect(x: x(now), y: 0, width: max(0, w - x(now)), height: base)), with: .color(p.text2.opacity(0.05)))
                    // cursor
                    let cx = x(sel)
                    var line = Path(); line.move(to: CGPoint(x: cx, y: 2)); line.addLine(to: CGPoint(x: cx, y: base))
                    g.stroke(line, with: .color((model.isLive ? p.text2 : p.solar).opacity(0.6)), style: StrokeStyle(lineWidth: 1, dash: [2, 3]))
                    // Moon only when the sun is down (solar elevation) and the array is not producing.
                    if !model.dayPhase(at: sel).isNight && win.set > win.rise {
                        let sun = arcPt(fNow)
                        g.fill(Path(ellipseIn: CGRect(x: sun.x - 9, y: sun.y - 9, width: 18, height: 18)),
                               with: .radialGradient(Gradient(colors: [p.solarBright.opacity(0.7), .clear]), center: sun, startRadius: 0, endRadius: 9))
                        g.fill(Path(ellipseIn: CGRect(x: sun.x - 4, y: sun.y - 4, width: 8, height: 8)), with: .color(p.solarBright))
                    } else {
                        // night: a moon on the cursor, just above the axis
                        let m = CGPoint(x: min(max(cx, 8), w - 8), y: base - 10)
                        g.fill(Path(ellipseIn: CGRect(x: m.x - 10, y: m.y - 10, width: 20, height: 20)),
                               with: .radialGradient(Gradient(colors: [p.moon.opacity(0.35), .clear]), center: m, startRadius: 0, endRadius: 10))
                        var moon = g.resolve(Image(systemName: "moon.fill"))
                        moon.shading = .color(p.moon)
                        g.draw(moon, in: CGRect(x: m.x - 5.5, y: m.y - 5.5, width: 11, height: 11))
                    }
                }
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                model.scrub(to: start.addingTimeInterval(Double(max(0, min(w, v.location.x)) / w) * dayLength))
            })
            .help(L("timeline.dragHint"))
        }
    }
}

// MARK: - KPIs

struct KPIRow: View {
    @Environment(AppModel.self) private var model
    var snapshot: DaySnapshot

    var body: some View {
        let s = snapshot
        let pts = model.todayPower.filter { $0.date <= s.time }
        let net = s.live?.gridKW ?? 0
        let netColor = net > 0.005 ? T.importC : net < -0.005 ? T.export : T.idle
        let todayNet = EnergyRatios.netGrid(s.totals)
        let phase = model.dayPhase(at: s.time)
        let cards = Group {
            KPICard(title: L("kpi.solarNow"), symbol: phase.symbol, color: phase.isNight ? T.moon : T.solar,
                    value: s.live?.pvKW.fixed(2) ?? "—", unit: "kW",
                    sub: s.peakPV.map { String(format: L("kpi.peak"), $0.kW.fixed(2), Clock.hm($0.at)) } ?? L("kpi.noPeak"),
                    spark: pts.map(\.pvKW))
            KPICard(title: L("kpi.homeNow"), symbol: "house.fill", color: T.home,
                    value: s.live?.loadKW?.fixed(2) ?? "—", unit: "kW",
                    sub: L("flow.solarShare") + " " + (s.live.flatMap(EnergyRatios.solarShareNow)?.percent ?? "—"),
                    spark: pts.compactMap(\.loadKW))
            KPICard(title: L("kpi.gridNow"), symbol: GridIcon.symbol, color: netColor,
                    value: s.live?.gridKW.map { abs($0).fixed(2) } ?? "—", unit: "kW",
                    sub: NetDirection(net) == .importing ? L("flow.importing") : NetDirection(net) == .exporting ? L("flow.exporting") : L("flow.noExchange"),
                    spark: pts.compactMap(\.gridKW))
            KPICard(title: L("kpi.solarToday"), symbol: phase.isNight ? "moon.stars.fill" : "sun.horizon.fill",
                    color: phase.isNight ? T.moon : T.solar,
                    value: s.totals.pvKWh.fixed(1), unit: "kWh", sub: vsYesterday(),
                    spark: Hourly.cumulative(s.hours) { $0.pvKWh })
            KPICard(title: L("kpi.netToday"), symbol: "arrow.left.arrow.right", color: todayNet > 0 ? T.importC : T.export,
                    value: todayNet.signedFixed1, unit: "kWh",
                    sub: String(format: L("kpi.netSub"), s.totals.importedKWh.fixed(1), s.totals.exportedKWh.fixed(1)),
                    spark: Hourly.cumulative(s.hours) { $0.importedKWh - $0.exportedKWh })
        }
        ViewThatFits(in: .horizontal) {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 170), spacing: 14), count: 5), spacing: 14) { cards }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 190), spacing: 14)], spacing: 14) { cards }
        }
    }

    func vsYesterday() -> String {
        guard let y = model.yesterdaySolar else { return L("kpi.vsYesterday.none") }
        guard let change = y.change else { return String(format: L("kpi.vsYesterday.kWh"), y.kWh.fixed(1)) }
        return String(format: L("kpi.vsYesterday"), change.formatted(.percent.precision(.fractionLength(0)).sign(strategy: .always())))
    }
}

struct KPICard: View {
    var title: String, symbol: String, color: Color
    var value: String, unit: String, sub: String
    var spark: [Double]
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) { IconBadge(symbol: symbol, color: color); CardTitle(text: title); Spacer(minLength: 0) }
            BigNumber(value: value, unit: unit, size: 28)
            Text(sub).font(T.mono(10)).foregroundStyle(T.text2).lineLimit(1).minimumScaleFactor(0.8)
            Sparkline(values: spark, color: color).frame(height: 34)
        }
        .card(padding: 14)
    }
}

// MARK: - Flow

struct EnergyFlowCard: View {
    @Environment(AppModel.self) private var model
    var live: APILive?
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack { CardTitle(text: L("overview.flow")); Spacer()
                if let t = live?.date {
                    // Gateway unreachable: the figures stop at the last reading — say so, in warning colour.
                    let stale = model.connection == .gatewayOffline && model.isLive
                    Text((stale ? L("overview.lastData") : L("overview.updated")) + " " + Clock.hms(t))
                        .font(T.mono(10, stale ? .semibold : .regular)).foregroundStyle(stale ? T.warn : T.text3)
                }
                // The gateway refreshes grid / home (meters) every ~5 min; the picture is that snapshot.
                if let age = live?.gridAgeS, age >= 60 {
                    Text(String(format: L("flow.gridAge"), Int(age / 60)))
                        .font(T.mono(10)).foregroundStyle(T.text3)
                        .help(L("flow.gridAge.help"))
                }
            }
            EnergyFlowView(live: live, ratedKW: model.ratedKW, animate: model.animating,
                           phase: model.isLive ? model.dayPhase() : model.dayPhase(at: model.replayTime ?? Date()),
                           nightCaption: model.nightCaption()).frame(height: 330)
            Divider().overlay(T.stroke)
            HStack(spacing: 16) {
                legend(T.solar, L("legend.solarHome"), live?.flows.solarToHome)
                legend(T.export, L("legend.solarGrid"), live?.flows.solarToGrid)
                legend(T.importC, L("legend.gridHome"), live?.flows.gridToHome)
                Spacer()
            }
        }
        .card()
    }
    func legend(_ c: Color, _ t: String, _ v: Double?) -> some View {
        HStack(spacing: 6) {
            Capsule().fill(c).frame(width: 14, height: 3)
            Text(t).font(.system(size: 11)).foregroundStyle(T.text2)
            Text(v.map { $0.fixed(2) + " kW" } ?? "—").font(T.mono(11)).foregroundStyle(T.text)
        }
    }
}

// MARK: - Efficiency

struct EfficiencyCard: View {
    @Environment(AppModel.self) private var model
    var totals: APIEnergy
    var live: APILive?

    var body: some View {
        let sc = EnergyRatios.selfConsumption(totals)
        let ss = EnergyRatios.selfSufficiency(totals)
        let now = GaugeMath.fraction(live?.pvKW, of: model.ratedKW)
        let net = EnergyRatios.netGrid(totals)
        VStack(alignment: .leading, spacing: 12) {
            CardTitle(text: L("overview.efficiency"))
            Grid(horizontalSpacing: 10, verticalSpacing: 10) {
                GridRow {
                    ArcGauge(title: L("gauge.selfConsumption"), caption: L("gauge.selfConsumption.caption"),
                             value: sc.map { $0.percent } ?? "—", fraction: sc ?? 0, color: T.export, tone: \.export)
                    ArcGauge(title: L("gauge.selfSufficiency"), caption: L("gauge.selfSufficiency.caption"),
                             value: ss.map { $0.percent } ?? "—", fraction: ss ?? 0, color: T.home, tone: \.home)
                }
                GridRow {
                    ArcGauge(title: L("gauge.nowRated"), caption: L("gauge.nowRated.caption"),
                             value: now.percent, fraction: now, color: T.solar, tone: \.solar)
                    ArcGauge(title: L("gauge.netGrid"), caption: net > 0 ? L("gauge.netGrid.import") : L("gauge.netGrid.export"),
                             value: net.signedFixed1, fraction: 0, color: net > 0 ? T.importC : T.export, tone: net > 0 ? \Pal.importC : \Pal.export,
                             centered: GaugeMath.centeredSpan(net, range: 20))
                }
            }
            Divider().overlay(T.stroke)
            GridBalance(totals: totals)
        }
        .card()
    }
}

/// 240° arc gauge from 150°, with ticks and a glowing end dot.
struct ArcGauge: View {
    var title: String, caption: String, value: String
    var fraction: Double
    var color: Color
    var tone: KeyPath<Pal, Color>
    /// Centered gauges fill a span of 0…1 around the middle instead of from the start.
    var centered: (start: Double, end: Double)?
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(spacing: 2) {
            ZStack {
                Canvas { g, size in draw(g, size) }
                Text(value).font(T.number(22)).foregroundStyle(T.text).minimumScaleFactor(0.7).offset(y: 4)
            }
            .frame(height: 104)
            Text(title).font(.system(size: 11, weight: .medium)).foregroundStyle(T.text2)
            Text(caption).font(.system(size: 9)).foregroundStyle(T.text3).lineLimit(1).minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }

    func draw(_ g: GraphicsContext, _ size: CGSize) {
        let p = Pal(scheme)
        let resolved = p[keyPath: tone]
        let c = CGPoint(x: size.width / 2, y: size.height * 0.56)
        let r = min(size.width, size.height * 1.15) / 2 - 10
        let start = 150.0, sweep = 240.0
        func ang(_ f: Double) -> Angle { .degrees(start + sweep * f) }
        var track = Path(); track.addArc(center: c, radius: r, startAngle: ang(0), endAngle: ang(1), clockwise: false)
        g.stroke(track, with: .color(p.stroke), style: StrokeStyle(lineWidth: 11, lineCap: .round))
        for i in 0...20 {
            let a = ang(Double(i) / 20).radians
            let major = i % 5 == 0
            let r0 = r - 11, r1 = r0 - (major ? 6 : 3)
            var t = Path()
            t.move(to: CGPoint(x: c.x + r0 * cos(a), y: c.y + r0 * sin(a)))
            t.addLine(to: CGPoint(x: c.x + r1 * cos(a), y: c.y + r1 * sin(a)))
            g.stroke(t, with: .color(p.text2.opacity(major ? 0.6 : 0.3)), lineWidth: major ? 1.2 : 0.8)
        }
        let (f0, f1) = centered ?? (0, min(1, max(0, fraction)))
        guard f1 - f0 > 0.001 else { return }
        let segs = max(2, Int(60 * (f1 - f0)))
        for i in 0..<segs {
            let a0 = f0 + (f1 - f0) * Double(i) / Double(segs), a1 = f0 + (f1 - f0) * Double(i + 1) / Double(segs)
            var seg = Path(); seg.addArc(center: c, radius: r, startAngle: ang(a0), endAngle: ang(a1 + 0.002), clockwise: false)
            let t = Double(i) / Double(segs)
            g.stroke(seg, with: .color(resolved.opacity(0.45 + 0.55 * (centered == nil ? t : 1))), style: StrokeStyle(lineWidth: 11, lineCap: .butt))
        }
        let endF = centered.map { $0.start < 0.5 ? $0.start : $0.end } ?? f1
        let ea = ang(endF).radians
        let e = CGPoint(x: c.x + r * cos(ea), y: c.y + r * sin(ea))
        g.fill(Path(ellipseIn: CGRect(x: e.x - 10, y: e.y - 10, width: 20, height: 20)),
               with: .radialGradient(Gradient(colors: [resolved.opacity(0.8), .clear]), center: e, startRadius: 0, endRadius: 10))
        g.fill(Path(ellipseIn: CGRect(x: e.x - 3.5, y: e.y - 3.5, width: 7, height: 7)), with: .color(.white.opacity(0.95)))
    }
}

struct GridBalance: View {
    var totals: APIEnergy
    var body: some View {
        let maxV = max(totals.importedKWh, totals.exportedKWh, 0.1)
        VStack(alignment: .leading, spacing: 8) {
            CardTitle(text: L("balance.title"))
            bar(L("balance.imported"), totals.importedKWh, maxV, T.importC)
            bar(L("balance.exported"), totals.exportedKWh, maxV, T.export)
            HStack {
                Text(L("balance.net")).font(.system(size: 11)).foregroundStyle(T.text2)
                Spacer()
                Text(EnergyRatios.netGrid(totals).signedFixed1 + " kWh").font(T.mono(11, .medium)).foregroundStyle(T.text)
            }
        }
    }
    func bar(_ t: String, _ v: Double, _ m: Double, _ c: Color) -> some View {
        HStack(spacing: 8) {
            Text(t).font(.system(size: 11)).foregroundStyle(T.text2).frame(width: 64, alignment: .leading)
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(T.track)
                    Capsule().fill(LinearGradient(colors: [c.opacity(0.5), c], startPoint: .leading, endPoint: .trailing))
                        .frame(width: max(4, g.size.width * v / m)).shadow(color: c.opacity(0.5), radius: 4)
                }
            }
            .frame(height: 7)
            Text(v.fixed(1)).font(T.mono(11)).foregroundStyle(T.text).frame(width: 44, alignment: .trailing)
        }
    }
}

// MARK: - Hourly energy

struct HourlyEnergyCard: View {
    var hours: [HourEnergy]
    var time: Date
    /// Stretches without samples: their energy is only known in total, never put into one hour.
    var gaps: [APIEnergyGap] = []
    /// First sample of the day; hours before it have no data.
    var dataFrom: Date?
    @State private var hover: Date?

    /// Hours with no (or only partial) data: before the first sample, or inside a gap.
    func isMissing(_ h: Date) -> Bool {
        let end = h.addingTimeInterval(3600)
        if let dataFrom, dataFrom.timeIntervalSince(LocalDay.start(time)) >= 15 * 60, h < dataFrom.addingTimeInterval(-15 * 60) {
            return true
        }
        return gaps.contains { g in g.start < end.addingTimeInterval(-15 * 60) && g.end > h.addingTimeInterval(15 * 60) }
    }

    var missingHours: [Date] {
        LocalDay.hours(time).filter { h in h <= time && isMissing(h) }
    }

    struct Bar: Identifiable, Equatable {
        var id: String { "\(hour.timeIntervalSince1970)-\(series)" }
        var hour: Date, series: String, kWh: Double, future: Bool
    }

    var bars: [Bar] {
        let byHour = Dictionary(hours.map { ($0.hour, $0) }, uniquingKeysWith: { a, _ in a })
        return LocalDay.hours(time).flatMap { h -> [Bar] in
            guard h <= time else { return [Bar(hour: h, series: "future", kWh: 0.06, future: true)] }
            let e = byHour[h] ?? HourEnergy(hour: h)
            let toGrid = e.exportedKWh, toHome = max(0, e.pvKWh - e.exportedKWh)
            return [Bar(hour: h, series: "solarHome", kWh: toHome, future: false),
                    Bar(hour: h, series: "solarGrid", kWh: toGrid, future: false),
                    Bar(hour: h, series: "gridHome", kWh: -e.importedKWh, future: false)]
        }
    }

    struct ChartData: Equatable { var missing: [Date], bars: [Bar], hover: Date? }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                CardTitle(text: L("overview.hourly"))
                Spacer()
                if let hover, let e = hours.first(where: { $0.hour == hover }) {
                    Text(Clock.hm(hover) + "  ☀︎ " + e.pvKWh.fixed(2)
                         + "  ↑ " + e.exportedKWh.fixed(2) + "  ↓ " + e.importedKWh.fixed(2) + " kWh")
                        .font(T.mono(10)).foregroundStyle(T.text)
                }
            }
            let shown = ChartData(missing: missingHours, bars: bars.filter { !isMissing($0.hour) || $0.future }, hover: hover)
            SteadyChart(data: shown, hold: hover != nil) { d in
                Chart {
                    // 数据缺失: greyed hour bands (no bars are drawn into them).
                    ForEach(d.missing, id: \.self) { h in
                        RectangleMark(xStart: .value(L("chart.time"), h), xEnd: .value(L("chart.time"), h.addingTimeInterval(3600)))
                            .foregroundStyle(T.track.opacity(0.55))
                    }
                    ForEach(d.bars) { b in
                        BarMark(x: .value(L("chart.time"), b.hour, unit: .hour), y: .value("kWh", b.kWh), width: .ratio(0.62))
                            .foregroundStyle(by: .value(L("chart.series"), b.series))
                            .cornerRadius(3)
                            .opacity(d.hover == nil || d.hover == b.hour ? 1 : 0.45)
                    }
                }
                .chartForegroundStyleScale(["solarHome": T.solar, "solarGrid": T.export, "gridHome": T.importC, "future": T.track])
                .chartLegend(.hidden)
                .chartXSelection(value: Binding(get: { hover }, set: { hover = $0.flatMap { d in Calendar.current.dateInterval(of: .hour, for: d)?.start } }))
                .chartXAxis { AxisMarks(values: .stride(by: .hour, count: 3)) { v in
                    AxisValueLabel { if let d = v.as(Date.self) { Text(Clock.hh(d)).foregroundStyle(T.text3) } }
                } }
                .chartYAxis { AxisMarks { _ in AxisGridLine().foregroundStyle(T.stroke); AxisValueLabel().foregroundStyle(T.text3) } }
                .frame(height: 200)
            }
            .equatable()
            HStack(spacing: 14) {
                dot(T.solar, L("legend.solarHome")); dot(T.export, L("legend.solarGrid")); dot(T.importC, L("legend.gridHome"))
                if !missingHours.isEmpty { dot(T.track, L("legend.missing")) }
            }
            ForEach(gaps.filter { $0.end <= time.addingTimeInterval(60) }, id: \.from) { g in
                Text(String(format: g.start < LocalDay.start(time) ? L("hourly.gapNote.crossDay") : L("hourly.gapNote"), Clock.hm(g.start), Clock.hm(g.end), g.pvKWh.fixed(1),
                            g.importedKWh.fixed(1), g.exportedKWh.fixed(1)))
                    .font(.caption).foregroundStyle(T.text3)
            }
            if let dataFrom, missingHours.contains(where: { $0 < dataFrom }), gaps.isEmpty || gaps.allSatisfy({ $0.start > dataFrom }) {
                Text(String(format: L("hourly.lateStart"), Clock.hm(dataFrom))).font(.caption).foregroundStyle(T.text3)
            }
        }
        .card()
    }
    func dot(_ c: Color, _ t: String) -> some View {
        HStack(spacing: 5) { RoundedRectangle(cornerRadius: 2).fill(c).frame(width: 9, height: 9); Text(t).font(.system(size: 10)).foregroundStyle(T.text2) }
    }
}

// MARK: - Power today

struct PowerTodayCard: View {
    @Environment(AppModel.self) private var model
    var time: Date
    @State private var hover: Date?

    struct ChartData: Equatable { var past: [APIPowerPoint], start: Date, lim: Double, hover: Date? }

    var body: some View {
        let pts = model.todayPower
        let past = pts.filter { $0.date <= time }
        let start = LocalDay.start(Date())
        let lim = max(6, model.ratedKW)
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                CardTitle(text: L("overview.powerToday"))
                Spacer()
                if let hover, let p = pts.min(by: { abs($0.date.timeIntervalSince(hover)) < abs($1.date.timeIntervalSince(hover)) }) {
                    Text(Clock.hm(p.date) + "  ☀︎ " + p.pvKW.fixed(2)
                         + "  ⌂ " + (p.loadKW?.fixed(2) ?? "—") + "  ⇄ " + (p.gridKW?.fixed(2) ?? "—") + " kW")
                        .font(T.mono(10)).foregroundStyle(T.text)
                }
            }
            if pts.isEmpty {
                Text(L("chart.empty")).font(.callout).foregroundStyle(T.text3).frame(maxWidth: .infinity, minHeight: 200)
            } else {
                SteadyChart(data: ChartData(past: past, start: start, lim: lim, hover: hover), hold: hover != nil) { d in
                    Chart {
                        ForEach(d.past) { p in
                            AreaMark(x: .value(L("chart.time"), p.date), y: .value("kW", p.pvKW), series: .value("s", "pv"))
                                .foregroundStyle(LinearGradient(colors: [T.solar.opacity(0.55), T.solar.opacity(0.02)], startPoint: .top, endPoint: .bottom))
                                .interpolationMethod(.monotone)
                            LineMark(x: .value(L("chart.time"), p.date), y: .value("kW", p.pvKW), series: .value("s", "pvLine"))
                                .foregroundStyle(T.solar).lineStyle(StrokeStyle(lineWidth: 1.8)).interpolationMethod(.monotone)
                            if let g = p.gridKW {
                                AreaMark(x: .value(L("chart.time"), p.date), y: .value("kW", g), series: .value("s", "grid"))
                                    .foregroundStyle(T.importC.opacity(0.10)).interpolationMethod(.monotone)
                                LineMark(x: .value(L("chart.time"), p.date), y: .value("kW", g), series: .value("s", "gridLine"))
                                    .foregroundStyle(T.importC).lineStyle(StrokeStyle(lineWidth: 1.4, dash: [4, 3])).interpolationMethod(.monotone)
                            }
                            if let l = p.loadKW {
                                LineMark(x: .value(L("chart.time"), p.date), y: .value("kW", l), series: .value("s", "load"))
                                    .foregroundStyle(T.home).lineStyle(StrokeStyle(lineWidth: 1.8)).interpolationMethod(.monotone)
                            }
                        }
                        RuleMark(y: .value("0", 0)).foregroundStyle(T.stroke)
                        if let last = d.past.last {
                            PointMark(x: .value(L("chart.time"), last.date), y: .value("kW", last.pvKW))
                                .symbolSize(60).foregroundStyle(T.solarBright)
                                .annotation(position: .top) { Circle().fill(T.solar.opacity(0.3)).frame(width: 18, height: 18).blur(radius: 4) }
                        }
                        if let hover = d.hover {
                            RuleMark(x: .value(L("chart.time"), hover)).foregroundStyle(T.text2.opacity(0.5)).lineStyle(StrokeStyle(lineWidth: 1, dash: [2, 3]))
                        }
                    }
                    .chartXScale(domain: d.start...LocalDay.end(d.start))
                    .chartYScale(domain: -d.lim...d.lim)
                    .chartXSelection(value: $hover)
                    .chartXAxis { AxisMarks(values: .stride(by: .hour, count: 3)) { v in
                        AxisGridLine().foregroundStyle(T.stroke)
                        AxisValueLabel { if let d = v.as(Date.self) { Text(Clock.hh(d)).foregroundStyle(T.text3) } }
                    } }
                    .chartYAxis { AxisMarks(values: .stride(by: 3)) { _ in AxisGridLine().foregroundStyle(T.stroke); AxisValueLabel().foregroundStyle(T.text3) } }
                    .frame(height: 200)
                }
                .equatable()
            }
            HStack(spacing: 14) {
                line(T.solar, L("series.solar"), false); line(T.home, L("series.home"), false); line(T.importC, L("legend.gridSigned"), true)
            }
        }
        .card()
    }
    func line(_ c: Color, _ t: String, _ dashed: Bool) -> some View {
        HStack(spacing: 5) {
            Path { $0.move(to: .zero); $0.addLine(to: CGPoint(x: 14, y: 0)) }
                .stroke(c, style: StrokeStyle(lineWidth: 2, dash: dashed ? [3, 2] : [])).frame(width: 14, height: 2)
            Text(t).font(.system(size: 10)).foregroundStyle(T.text2)
        }
    }
}
