import Charts
import SwiftUI
import SunPulseClient

struct OverviewView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                HStack(alignment: .top, spacing: 16) {
                    Card(title: L("overview.flow")) {
                        EnergyFlowView(live: model.live).frame(height: 260)
                    }
                    .frame(minWidth: 380)
                    Card(title: L("overview.today")) {
                        GaugeRow()
                        Divider()
                        BalanceBar(today: model.today)
                    }
                }
                Card(title: L("overview.powerToday")) { PowerChart(points: model.todayPower).frame(height: 220) }
                Card(title: L("nav.panels")) { PanelMiniGrid(inverters: model.inverters) }
                if let t = model.lastUpdate {
                    Text(L("overview.updated")) + Text(" ") + Text(t, format: .dateTime.hour().minute().second())
                }
            }
            .padding(20)
            .font(.body)
        }
    }
}

struct GaugeRow: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let t = model.today
        let net = t.map(EnergyRatios.netGrid)
        let exchange = (t?.importedKWh ?? 0) + (t?.exportedKWh ?? 0)
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 2), spacing: 16) {
            HalfGauge(fraction: exchange > 0 ? (t?.importedKWh ?? 0) / exchange : 0,
                      value: net.map { $0.kWh } ?? "—", title: L("gauge.netGrid"),
                      caption: (net ?? 0) > 0 ? L("gauge.netGrid.import") : L("gauge.netGrid.export"),
                      tint: (net ?? 0) > 0 ? Palette.grid : Palette.export)
            HalfGauge(fraction: t.flatMap(EnergyRatios.selfConsumption) ?? 0,
                      value: t.flatMap(EnergyRatios.selfConsumption)?.percent ?? "—",
                      title: L("gauge.selfConsumption"), caption: L("gauge.selfConsumption.caption"), tint: Palette.solar)
            HalfGauge(fraction: t.flatMap(EnergyRatios.selfSufficiency) ?? 0,
                      value: t.flatMap(EnergyRatios.selfSufficiency)?.percent ?? "—",
                      title: L("gauge.selfSufficiency"), caption: L("gauge.selfSufficiency.caption"), tint: Palette.home)
            HalfGauge(fraction: model.ratedKW > 0 ? (model.live?.pvKW ?? 0) / model.ratedKW : 0,
                      value: (model.live?.pvKW ?? 0).formatted(.number.precision(.fractionLength(2))) + " / "
                          + model.ratedKW.formatted(.number.precision(.fractionLength(1))) + " kW",
                      title: L("gauge.nowRated"), caption: L("gauge.nowRated.caption"), tint: Palette.solar)
        }
    }
}

struct HalfGauge: View {
    var fraction: Double
    var value: String
    var title: String
    var caption: String
    var tint: Color

    var body: some View {
        VStack(spacing: 4) {
            ZStack(alignment: .bottom) {
                Arc().stroke(.quaternary, style: StrokeStyle(lineWidth: 10, lineCap: .round))
                Arc().trim(from: 0, to: min(1, max(0, fraction)))
                    .stroke(tint, style: StrokeStyle(lineWidth: 10, lineCap: .round))
                Text(value).font(.system(.callout, design: .rounded).weight(.semibold)).monospacedDigit()
                    .minimumScaleFactor(0.6).lineLimit(1).padding(.horizontal, 18)
            }
            .frame(height: 64)
            Text(title).font(.subheadline.weight(.medium))
            Text(caption).font(.caption).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }

    struct Arc: Shape {
        func path(in r: CGRect) -> Path {
            let radius = min(r.width / 2, r.height) - 6
            var p = Path()
            p.addArc(center: CGPoint(x: r.midX, y: r.maxY), radius: radius,
                     startAngle: .degrees(180), endAngle: .degrees(0), clockwise: false)
            return p
        }
    }
}

/// Today: imported vs exported, net = imported − exported.
struct BalanceBar: View {
    var today: APIEnergy?

    var body: some View {
        let imp = today?.importedKWh ?? 0, exp = today?.exportedKWh ?? 0
        let scale = max(imp, exp, 0.001)
        VStack(alignment: .leading, spacing: 8) {
            Text(L("balance.title")).font(.subheadline.weight(.medium))
            row(L("balance.imported"), imp, imp / scale, Palette.grid)
            row(L("balance.exported"), exp, exp / scale, Palette.export)
            HStack {
                Text(L("balance.net"))
                Spacer()
                Text((imp - exp).kWh).monospacedDigit().fontWeight(.semibold)
            }
            .font(.callout)
        }
    }

    func row(_ label: String, _ v: Double, _ f: Double, _ c: Color) -> some View {
        HStack {
            Text(label).font(.callout).frame(width: 64, alignment: .leading)
            GeometryReader { g in
                Capsule().fill(.quaternary)
                    .overlay(alignment: .leading) { Capsule().fill(c).frame(width: g.size.width * f) }
            }
            .frame(height: 10)
            Text(v.kWh).font(.callout).monospacedDigit().frame(width: 90, alignment: .trailing)
        }
    }
}

struct PowerChart: View {
    var points: [APIPowerPoint]

    var body: some View {
        if points.isEmpty {
            ContentUnavailableView(L("chart.empty"), systemImage: "chart.xyaxis.line")
        } else {
            Chart {
                ForEach(points) { p in
                    AreaMark(x: .value(L("chart.time"), p.date), y: .value("kW", p.pvKW))
                        .foregroundStyle(by: .value(L("chart.series"), L("series.solar")))
                        .opacity(0.35)
                    LineMark(x: .value(L("chart.time"), p.date), y: .value("kW", p.pvKW))
                        .foregroundStyle(by: .value(L("chart.series"), L("series.solar")))
                    if let load = p.loadKW {
                        LineMark(x: .value(L("chart.time"), p.date), y: .value("kW", load))
                            .foregroundStyle(by: .value(L("chart.series"), L("series.home")))
                    }
                    if let grid = p.gridKW {
                        LineMark(x: .value(L("chart.time"), p.date), y: .value("kW", grid))
                            .foregroundStyle(by: .value(L("chart.series"), L("series.grid")))
                    }
                }
            }
            .chartForegroundStyleScale([L("series.solar"): Palette.solar, L("series.home"): Palette.home,
                                        L("series.grid"): Palette.grid])
            .chartYAxisLabel("kW")
            .chartXAxis { AxisMarks(values: .stride(by: .hour, count: 3)) { AxisGridLine(); AxisValueLabel(format: .dateTime.hour()) } }
        }
    }
}

struct PanelMiniGrid: View {
    var inverters: [APIInverter]

    var body: some View {
        if inverters.isEmpty {
            ContentUnavailableView(L("panels.empty"), systemImage: "moon.stars", description: Text(L("panels.empty.detail")))
                .frame(height: 140)
        } else {
            let peak = max(inverters.map(\.acKW).max() ?? 0, 0.001)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 34), spacing: 6)], spacing: 6) {
                ForEach(inverters) { inv in
                    RoundedRectangle(cornerRadius: 5)
                        .fill(Palette.solar.opacity(0.15 + 0.85 * inv.acKW / peak))
                        .frame(height: 34)
                        .help("…" + inv.serial.suffix(4) + " · " + inv.acKW.kW)
                }
            }
        }
    }
}
