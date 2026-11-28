import SwiftUI
import Charts
import SunPulseClient
import SunPulseKit

/// Multi-day comparison for one panel: each day's 15-minute curve on one clock axis, in watts or
/// relative to its same-facing peers. Opened from the panel inspector.
struct PanelOverlaySheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    var panel: PanelInfo
    /// Every panel's serial (the peers without a roof layout).
    var allSerials: [String]

    @State private var span = 7
    @State private var mode: PanelOverlay.Mode = .watts
    @State private var slots: [APIInverterSlot] = []
    @State private var loading = true
    @State private var failed = false
    @State private var highlighted: String?

    static let spans = [3, 7, 14, 30]

    /// Same-facing panels (with a roof layout), else the whole array; never empty of the panel itself.
    var peers: (serials: Set<String>, sameFacing: Bool) {
        let facings = model.panelFacings
        if let f = facings[panel.id] {
            return (Set(facings.filter { $0.value == f }.map(\.key)), true)
        }
        return (Set(allSerials), false)
    }

    /// Not enough peers to compare against (the ratio view and the peer columns stay empty).
    var fewPeers: Bool { peers.serials.subtracting([panel.id]).count < PanelOverlay.minPeers }

    var result: PanelOverlay.Result {
        PanelOverlay.build(slots: slots, serial: panel.id, peers: peers.serials, mode: mode)
    }

    var body: some View {
        let r = result, today = LocalDay.string(Date())
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(String(format: L("overlay.title"), panel.label)).font(T.number(20))
                    Text(LD(peers.sameFacing ? "overlay.peers.facing" : "overlay.peers.all"))
                        .font(.system(size: 11)).foregroundStyle(T.text2)
                }
                Spacer()
                Button(L("overlay.done")) { dismiss() }.keyboardShortcut(.cancelAction)
            }
            HStack {
                Picker("", selection: $span) {
                    ForEach(Self.spans, id: \.self) { Text(String(format: L("overlay.days"), $0)).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
                Spacer()
                Picker("", selection: $mode) {
                    Text(L("overlay.mode.watts")).tag(PanelOverlay.Mode.watts)
                    Text(L("overlay.mode.ratio")).tag(PanelOverlay.Mode.ratio)
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
            }
            chart(r, today: today)
                .frame(minHeight: 260)
                .overlay {
                    if loading { ProgressView().controlSize(.small) }
                    else if failed { Text(L("overlay.failed")).font(.caption).foregroundStyle(T.text3) }
                    else if r.points.isEmpty {
                        Text(mode == .ratio && fewPeers ? String(format: L("overlay.fewPeers"), PanelOverlay.minPeers) : L("chart.empty"))
                            .font(.caption).foregroundStyle(T.text3).multilineTextAlignment(.center)
                    }
                }
            Text(LD(mode == .watts ? "overlay.note.watts" : "overlay.note.ratio"))
                .font(.system(size: 10)).foregroundStyle(T.text3).fixedSize(horizontal: false, vertical: true)
            dayTable(r, today: today)
        }
        .padding(20)
        .frame(minWidth: 640, idealWidth: 720, minHeight: 560, idealHeight: 640)
        .task(id: span) { await load() }
    }

    func load() async {
        loading = true; failed = false
        let now = Date()
        let from = LocalDay.calendar.date(byAdding: .day, value: -(span - 1), to: LocalDay.start(now))!
        let serials = Array(peers.serials.union([panel.id])).sorted()
        do {
            slots = try await model.client().panelSlots(from: from, to: now.addingTimeInterval(60), serials: serials)
        } catch {
            slots = []; failed = true
        }
        loading = false
    }

    func color(_ day: String, days: [String], today: String) -> Color {
        if day == today { return T.solar }
        let past = days.filter { $0 != today }
        let i = Double(past.firstIndex(of: day) ?? 0), n = Double(max(1, past.count - 1))
        return T.home.opacity(0.3 + 0.6 * (past.count > 1 ? i / n : 1)) // older = fainter
    }

    func chart(_ r: PanelOverlay.Result, today: String) -> some View {
        let days = r.days.map(\.day)
        let hours = r.points.map(\.hour)
        let lo = max(0, (hours.min() ?? 6).rounded(.down)), hi = min(24, (hours.max() ?? 18).rounded(.up))
        let maxV = r.points.map(\.value).max() ?? 0
        let yTop = mode == .ratio ? max(1.5, min(2, maxV * 1.1)) : max(50, maxV * 1.1)
        return Chart {
            if mode == .ratio {
                RuleMark(y: .value("r", 1)).foregroundStyle(T.text3).lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
            }
            ForEach(Array(r.points.enumerated()), id: \.offset) { _, p in
                let dim = highlighted != nil && highlighted != p.day
                LineMark(x: .value(L("chart.time"), p.hour), y: .value("v", min(p.value, yTop)),
                         series: .value("s", "\(p.day)#\(p.segment)"))
                    .foregroundStyle(color(p.day, days: days, today: today).opacity(dim ? 0.12 : 1))
                    .lineStyle(StrokeStyle(lineWidth: p.day == today || highlighted == p.day ? 2.2 : 1.3))
                    .interpolationMethod(.monotone)
            }
        }
        .chartXScale(domain: lo...max(lo + 1, hi))
        .chartYScale(domain: 0...yTop)
        .chartXAxis { AxisMarks(values: .stride(by: 2)) { v in
            AxisGridLine().foregroundStyle(T.stroke)
            AxisValueLabel { if let h = v.as(Double.self) { Text(String(format: "%02d", Int(h))).foregroundStyle(T.text3) } }
        } }
        .chartYAxis { AxisMarks { v in
            AxisGridLine().foregroundStyle(T.stroke)
            AxisValueLabel {
                if let y = v.as(Double.self) {
                    Text(mode == .ratio ? y.formatted(.percent.precision(.fractionLength(0))) : y.fixed(0) + " W")
                        .foregroundStyle(T.text3)
                }
            }
        } }
    }

    func dayTable(_ r: PanelOverlay.Result, today: String) -> some View {
        let days = r.days.map(\.day)
        return ScrollView {
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                GridRow {
                    Text(L("overlay.col.day")); Text(L("overlay.col.kWh")).gridColumnAlignment(.trailing)
                    Text(L("overlay.col.peers")).gridColumnAlignment(.trailing)
                    Text(L("overlay.col.vsPeers")).gridColumnAlignment(.trailing)
                }
                .font(.system(size: 10, weight: .semibold)).foregroundStyle(T.text3)
                ForEach(r.days.reversed(), id: \.day) { d in
                    GridRow {
                        HStack(spacing: 6) {
                            RoundedRectangle(cornerRadius: 1.5).fill(color(d.day, days: days, today: today)).frame(width: 12, height: 3)
                            Text(dayLabel(d.day, today: today))
                        }
                        Text(d.kWh.map { $0.fixed(2) } ?? "—")
                        Text(d.peerKWh.map { $0.fixed(2) } ?? "—").foregroundStyle(T.text2)
                        Text(d.relative.map { $0.formatted(.percent.precision(.fractionLength(0)).sign(strategy: .always())) } ?? "—")
                            .foregroundStyle(relColor(d.relative))
                    }
                    .font(T.mono(11))
                    .opacity(highlighted == nil || highlighted == d.day ? 1 : 0.45)
                    .contentShape(Rectangle())
                    .onTapGesture { highlighted = highlighted == d.day ? nil : d.day }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxHeight: 200)
    }

    func relColor(_ r: Double?) -> Color {
        guard let r else { return T.text3 }
        return r < -0.25 ? T.alert : r < -0.10 ? T.warn : T.text
    }

    func dayLabel(_ day: String, today: String) -> String {
        guard day != today else { return L("overlay.today") }
        let f = DateFormatter(); f.timeZone = LocalDay.timeZone; f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"
        guard let d = f.date(from: day) else { return day }
        return d.formatted(.site.month(.twoDigits).day(.twoDigits).weekday(.abbreviated))
    }
}
