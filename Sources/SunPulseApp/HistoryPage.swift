import Charts
import SwiftUI
import SunPulseClient
import SunPulseKit

// MARK: - Period

enum HistoryPeriod: String, CaseIterable, Identifiable {
    case day, week, month, year
    var id: String { rawValue }
    static let settingKey = "ui.historyPeriod"

    var title: String {
        switch self {
        case .day: L("history.day"); case .week: L("history.week"); case .month: L("history.month"); case .year: L("history.year")
        }
    }
    var currentTitle: String {
        switch self {
        case .day: L("history.today"); case .week: L("history.thisWeek"); case .month: L("history.thisMonth"); case .year: L("history.thisYear")
        }
    }
    var compareTitle: String {
        switch self {
        case .day: L("history.vsDay"); case .week: L("history.vsWeek"); case .month: L("history.vsMonth"); case .year: L("history.vsYear")
        }
    }
    var component: Calendar.Component {
        switch self { case .day: .day; case .week: .weekOfYear; case .month: .month; case .year: .year }
    }

    /// First local day of the period containing `date` (weeks start on the locale's first weekday).
    func start(of date: Date, _ cal: Calendar) -> Date {
        switch self {
        case .day: cal.startOfDay(for: date)
        case .week: cal.dateInterval(of: .weekOfYear, for: date)!.start
        case .month: cal.dateInterval(of: .month, for: date)!.start
        case .year: cal.dateInterval(of: .year, for: date)!.start
        }
    }
    func end(of start: Date, _ cal: Calendar) -> Date { cal.date(byAdding: component, value: 1, to: start)! }
}

/// The calendar used for periods: the site's time zone, the UI locale's first weekday.
func historyCalendar(_ tz: TimeZone) -> Calendar {
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = tz
    cal.locale = uiLocale
    cal.firstWeekday = uiLocale.calendar.firstWeekday
    cal.minimumDaysInFirstWeek = uiLocale.calendar.minimumDaysInFirstWeek
    return cal
}

func dayKey(_ d: Date, _ cal: Calendar) -> String {
    let c = cal.dateComponents([.year, .month, .day], from: d)
    return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
}

// MARK: - Derived data (computed once per report, not per render)

struct HistoryDerived {
    struct StackBar: Identifiable {
        var id: String { key + series }
        var key: String, date: Date, series: String, kWh: Double, partial: Bool
    }
    struct NetPoint: Identifiable { var id: String { key }; var key: String; var date: Date; var kWh: Double }
    /// A power point plus its run number: lines break wherever samples are more than 15 min apart.
    struct SegPoint: Identifiable { var id: Int64 { p.ts }; var p: APIPowerPoint; var seg: Int }
    struct PanelBar: Identifiable { var id: String { serial }; var serial: String; var label: String; var group: String; var kWh: Double }

    var report: APIHistory
    var bars: [StackBar] = []
    var net: [NetPoint] = []
    var expected: [NetPoint] = []
    var cumulative: [NetPoint] = []
    var hours: [HourEnergy] = []
    var power: [SegPoint] = []
    var panels: [PanelBar] = []
    var tableRows: [APIEnergy] = []

    init(report: APIHistory, period: HistoryPeriod, cal: Calendar, labels: [String: String], groups: [Int64: String]) {
        self.report = report
        let f = DateFormatter(); f.calendar = cal; f.timeZone = cal.timeZone; f.locale = Locale(identifier: "en_US_POSIX")
        func date(_ p: String) -> Date {
            f.dateFormat = p.count == 10 ? "yyyy-MM-dd" : p.count == 7 ? "yyyy-MM" : "yyyy"
            return f.date(from: p) ?? Date.distantPast
        }
        if period == .day {
            hours = Hourly.fromSlots(report.slots, calendar: cal)
            // Already 5-minute steps (≤ 288 points); split into runs at gaps.
            var seg = 0, last: Int64?
            power = report.power.map { p in
                if let l = last, p.ts - l > 900 { seg += 1 }
                last = p.ts
                return SegPoint(p: p, seg: seg)
            }
            panels = report.panels.map { p in
                PanelBar(serial: p.serial, label: labels[p.serial] ?? String(p.serial.suffix(4)),
                         group: p.groupID.flatMap { groups[$0] } ?? L("panels.group.unassigned"), kWh: p.kWh)
            }.sorted { ($0.group, $0.label) < ($1.group, $1.label) }
            tableRows = hours.map { h in
                var e = APIEnergy(period: Clock.hm(h.hour), pvKWh: h.pvKWh, importedKWh: h.importedKWh,
                                  exportedKWh: h.exportedKWh, loadKWh: h.loadKWh)
                e.missingMinutes = nil
                return e
            }
        } else {
            for r in report.rows {
                let d = date(r.period)
                let partial = period != .year && r.isPartial
                bars.append(StackBar(key: r.period, date: d, series: "solarHome", kWh: max(0, r.pvKWh - r.exportedKWh), partial: partial))
                bars.append(StackBar(key: r.period, date: d, series: "solarGrid", kWh: r.exportedKWh, partial: partial))
                bars.append(StackBar(key: r.period, date: d, series: "gridHome", kWh: r.importedKWh, partial: partial))
                net.append(NetPoint(key: r.period, date: d, kWh: r.importedKWh - r.exportedKWh))
            }
            expected = report.expected.map { NetPoint(key: $0.day, date: date($0.day), kWh: $0.kWh) }
            if period == .year {
                var sum = 0.0
                cumulative = report.rows.map { sum += $0.pvKWh; return NetPoint(key: $0.period, date: date($0.period), kWh: sum) }
            }
            tableRows = report.rows
        }
    }
}

// MARK: - Page

struct HistoryPage: View {
    @Environment(AppModel.self) private var model
    @State private var period: HistoryPeriod = .day
    @State private var anchor = Date()
    @State private var derived: HistoryDerived?
    @State private var loading = false
    @State private var failed = false
    @State private var pickerOpen = false
    @State private var cache: [String: HistoryDerived] = [:]

    private var cal: Calendar { historyCalendar(model.siteTimeZone) }
    private var start: Date { period.start(of: anchor, cal) }
    private var end: Date { period.end(of: start, cal) }
    private var isCurrent: Bool { start <= Date() && Date() < end }
    private var key: String { period.rawValue + "|" + dayKey(start, cal) }

    var body: some View {
        Page(header: nil) {
            header
            if let d = derived {
                content(d)
            } else if failed {
                Text(L("history.unavailable")).foregroundStyle(T.text3).frame(maxWidth: .infinity, minHeight: 240).card()
            } else {
                ProgressView().frame(maxWidth: .infinity, minHeight: 240)
            }
        }
        .onAppear {
            // A launch argument (`-SunPulseHistoryPeriod week`) wins, for checks and screenshots.
            let raw = UserDefaults.standard.string(forKey: "SunPulseHistoryPeriod") ?? model.site.settings[HistoryPeriod.settingKey]
            if let raw, let p = HistoryPeriod(rawValue: raw) { period = p }
        }
        .onChange(of: period) { _, p in model.site.set(HistoryPeriod.settingKey, p.rawValue) }
        .task(id: key) {
            // The current period refreshes every minute; past periods are fetched once.
            if let c = cache[key] { derived = c } else { derived = nil }
            repeat {
                await load()
                guard isCurrent else { break }
                try? await Task.sleep(nanoseconds: 60_000_000_000)
            } while !Task.isCancelled
        }
    }

    private func load() async {
        let k = key, p = period, s = dayKey(start, cal), c = cal
        loading = true
        defer { loading = false }
        do {
            let r = try await model.client().history(period: p.rawValue, start: s)
            let labels = Dictionary(model.panelSummary.panels.map { ($0.inverter.serial, $0.label) }, uniquingKeysWith: { a, _ in a })
            let groups = Dictionary(model.panelGroups.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
            let d = HistoryDerived(report: r, period: p, cal: c, labels: labels, groups: groups)
            cache[k] = d
            if k == key { derived = d; failed = false }
        } catch {
            if k == key, derived == nil { failed = true }
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 10) {
            Picker("", selection: $period) {
                ForEach(HistoryPeriod.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented).labelsHidden().frame(width: 220)
            Button { step(-1) } label: { Image(systemName: "chevron.left") }
                .nativeButton()
                .help(L("history.previous"))
            Button { pickerOpen.toggle() } label: {
                HStack(spacing: 6) {
                    Image(systemName: "calendar")
                    Text(periodLabel).font(.system(size: 12, weight: .medium)).monospacedDigit()
                }
            }
            .nativeButton()
            .popover(isPresented: $pickerOpen, arrowEdge: .bottom) {
                HistoryCalendarPicker(period: period, selection: start, cal: cal) { picked in
                    anchor = picked
                    pickerOpen = false
                }
                .environment(model)
            }
            Button { step(1) } label: { Image(systemName: "chevron.right") }
                .nativeButton()
                .disabled(end > Date())
                .help(L("history.next"))
            Button(period.currentTitle) { anchor = Date() }.nativeButton().disabled(isCurrent)
            Spacer()
            if loading { ProgressView().controlSize(.small) }
        }
    }

    private func step(_ n: Int) {
        if let d = cal.date(byAdding: period.component, value: n, to: start) { anchor = d }
    }

    private var periodLabel: String {
        let loc = uiLocale
        switch period {
        case .day: return start.formatted(Date.FormatStyle(date: .long, time: .omitted, locale: loc, calendar: cal, timeZone: cal.timeZone))
        case .week:
            let last = cal.date(byAdding: .day, value: 6, to: start)!
            let md = Date.FormatStyle(locale: loc, calendar: cal, timeZone: cal.timeZone).month(.abbreviated).day()
            let sameMonth = cal.component(.month, from: start) == cal.component(.month, from: last)
            let tail = sameMonth ? last.formatted(Date.FormatStyle(locale: loc, calendar: cal, timeZone: cal.timeZone).day()) : last.formatted(md)
            return start.formatted(md) + "–" + tail + String(format: L("history.weekNumber"), cal.component(.weekOfYear, from: start))
        case .month: return start.formatted(Date.FormatStyle(locale: loc, calendar: cal, timeZone: cal.timeZone).year().month(.wide))
        case .year: return start.formatted(Date.FormatStyle(locale: loc, calendar: cal, timeZone: cal.timeZone).year())
        }
    }

    // MARK: Content

    @ViewBuilder private func content(_ d: HistoryDerived) -> some View {
        let r = d.report
        kpis(r)
        notes(r)
        switch period {
        case .day:
            DayPowerCard(points: d.power, gaps: r.gaps, day: start, cal: cal, sun: model.solarDay(for: start.addingTimeInterval(12 * 3600)), ratedKW: model.ratedKW)
            HourlyEnergyCard(hours: d.hours, time: min(Date(), end.addingTimeInterval(-1)),
                             gaps: r.gaps, dataFrom: r.totals.dataFrom.map { Date(timeIntervalSince1970: TimeInterval($0)) })
            if !d.panels.isEmpty { PanelDayCard(panels: d.panels) }
        case .week, .month:
            PeriodBarsCard(d: d, period: period, start: start, end: end, cal: cal)
        case .year:
            PeriodBarsCard(d: d, period: period, start: start, end: end, cal: cal)
            CumulativeCard(points: d.cumulative, start: start, end: end)
        }
        HistoryTable(rows: d.tableRows, period: period)
    }

    private func kpis(_ r: APIHistory) -> some View {
        let t = r.totals
        let ratioBase = APIEnergy(period: "", pvKWh: r.completeTotals.pvKWh, importedKWh: r.completeTotals.importedKWh,
                                  exportedKWh: r.completeTotals.exportedKWh, loadKWh: r.completeTotals.loadKWh)
        return LazyVGrid(columns: [GridItem(.adaptive(minimum: 124), spacing: 12)], spacing: 12) {
            StatCard(title: L("history.total.solar"), value: t.pvKWh.fixed(1), unit: "kWh", sub: compare(r), color: T.solar)
            StatCard(title: L("history.total.home"), value: t.loadKWh.fixed(1), unit: "kWh", color: T.home)
            StatCard(title: L("history.total.imported"), value: t.importedKWh.fixed(1), unit: "kWh", color: T.importC)
            StatCard(title: L("history.total.exported"), value: t.exportedKWh.fixed(1), unit: "kWh", color: T.export)
            StatCard(title: L("history.kpi.net"), value: EnergyRatios.netGrid(t).signedFixed1, unit: "kWh",
                     sub: EnergyRatios.netGrid(t) > 0 ? L("history.net.import") : L("history.net.export"),
                     color: EnergyRatios.netGrid(t) > 0 ? T.importC : T.export)
            StatCard(title: L("gauge.selfSufficiency"), value: EnergyRatios.selfSufficiency(ratioBase)?.percent ?? "—",
                     sub: r.partialDays > 0 && period != .day ? L("history.kpi.completeOnly") : nil)
            StatCard(title: L("history.peak"), value: r.peakKW.map { $0.fixed(2) } ?? "—", unit: r.peakKW == nil ? nil : "kW",
                     sub: r.peakTs.map { peakWhen(Date(timeIntervalSince1970: TimeInterval($0))) }, color: T.solarBright)
            if period != .day {
                StatCard(title: L("history.bestDay"), value: r.bestDay.map { $0.pvKWh.fixed(1) } ?? "—", unit: r.bestDay == nil ? nil : "kWh",
                         sub: r.bestDay.map { shortDay($0.period) }, color: T.solar)
            }
        }
    }

    private func compare(_ r: APIHistory) -> String? {
        guard let c = r.comparison, c.previous.pvKWh > 0.05 else { return nil }
        let pct = (c.current.pvKWh - c.previous.pvKWh) / c.previous.pvKWh
        return period.compareTitle + " " + pct.formatted(.percent.precision(.fractionLength(0)).sign(strategy: .always()))
    }

    private func peakWhen(_ d: Date) -> String {
        let style = Date.FormatStyle(locale: uiLocale, calendar: cal, timeZone: cal.timeZone)
        let time = d.formatted(style.hour().minute())
        return period == .day ? time : d.formatted(style.month(.abbreviated).day()) + " " + time
    }

    private func shortDay(_ p: String) -> String {
        let f = DateFormatter(); f.calendar = cal; f.timeZone = cal.timeZone; f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"
        guard let d = f.date(from: p) else { return p }
        return d.formatted(Date.FormatStyle(locale: uiLocale, calendar: cal, timeZone: cal.timeZone).month(.abbreviated).day().weekday(.abbreviated))
    }

    @ViewBuilder private func notes(_ r: APIHistory) -> some View {
        if period == .day, r.totals.isPartial {
            Text(r.totals.dataFrom.map { String(format: L("history.partialFrom"), Clock.hm(Date(timeIntervalSince1970: TimeInterval($0)))) }
                 ?? L("history.partial"))
                .font(.caption).foregroundStyle(T.warn)
        } else if period != .day, r.partialDays > 0 {
            Text(String(format: L("history.partialNote"), r.partialDays)).font(.caption).foregroundStyle(T.text3)
        }
        // Energy of a gap across midnight is in no day's total: always say so, with the figures.
        ForEach(r.gaps.filter(crossesMidnight), id: \.from) { g in
            Text(String(format: L("hourly.gapNote.crossDay"), gapTime(g.start), gapTime(g.end), g.pvKWh.fixed(1),
                        g.importedKWh.fixed(1), g.exportedKWh.fixed(1)))
                .font(.caption).foregroundStyle(T.text3)
        }
        if period != .day {
            ForEach(r.gaps.filter { !crossesMidnight($0) && $0.end.timeIntervalSince($0.start) >= 3600 }, id: \.from) { g in
                Text(String(format: L("history.gapLine"), gapTime(g.start), gapTime(g.end), g.pvKWh.fixed(1)))
                    .font(.caption).foregroundStyle(T.text3)
            }
        }
    }

    private func crossesMidnight(_ g: APIEnergyGap) -> Bool { !cal.isDate(g.start, inSameDayAs: g.end) }
    private func gapTime(_ d: Date) -> String {
        d.formatted(Date.FormatStyle(locale: uiLocale, calendar: cal, timeZone: cal.timeZone).month(.abbreviated).day().hour().minute())
    }
}

// MARK: - Day: power curve

struct DayPowerCard: View {
    var points: [HistoryDerived.SegPoint]
    var gaps: [APIEnergyGap]
    var day: Date
    var cal: Calendar
    var sun: SolarClock.Day?
    var ratedKW: Double
    @State private var hover: Date?

    var body: some View {
        let dayEnd = cal.date(byAdding: .day, value: 1, to: day)!
        let lim = max(6, ratedKW)
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                CardTitle(text: L("history.powerCurve"))
                Spacer()
                if let hover, let p = points.map(\.p).min(by: { abs($0.date.timeIntervalSince(hover)) < abs($1.date.timeIntervalSince(hover)) }),
                   abs(p.date.timeIntervalSince(hover)) < 900 {
                    Text(Clock.hm(p.date) + "  ☀︎ " + p.pvKW.fixed(2) + "  ⌂ " + (p.loadKW?.fixed(2) ?? "—")
                         + "  ⇄ " + (p.gridKW?.fixed(2) ?? "—") + " kW")
                        .font(T.mono(10)).foregroundStyle(T.text)
                }
            }
            if points.isEmpty {
                Text(L("history.noCurve")).font(.callout).foregroundStyle(T.text3).frame(maxWidth: .infinity, minHeight: 200)
            } else {
                Chart {
                    // Night shading from sunrise / sunset at the site's location.
                    if let rise = sun?.sunrise, let set = sun?.sunset {
                        RectangleMark(xStart: .value("t", day), xEnd: .value("t", rise))
                            .foregroundStyle(T.track.opacity(0.35))
                        RectangleMark(xStart: .value("t", set), xEnd: .value("t", dayEnd))
                            .foregroundStyle(T.track.opacity(0.35))
                    }
                    ForEach(gaps.filter { $0.to - $0.from >= 900 }, id: \.from) { g in
                        RectangleMark(xStart: .value("t", max(g.start, day)), xEnd: .value("t", min(g.end, dayEnd)))
                            .foregroundStyle(T.warn.opacity(0.10))
                    }
                    ForEach(points) { sp in
                        let p = sp.p, s = sp.seg
                        AreaMark(x: .value(L("chart.time"), p.date), y: .value("kW", p.pvKW), series: .value("s", "pv\(s)"))
                            .foregroundStyle(LinearGradient(colors: [T.solar.opacity(0.45), T.solar.opacity(0.02)], startPoint: .top, endPoint: .bottom))
                        LineMark(x: .value(L("chart.time"), p.date), y: .value("kW", p.pvKW), series: .value("s", "pvLine\(s)"))
                            .foregroundStyle(T.solar).lineStyle(StrokeStyle(lineWidth: 1.6))
                        if let l = p.loadKW {
                            LineMark(x: .value(L("chart.time"), p.date), y: .value("kW", l), series: .value("s", "load\(s)"))
                                .foregroundStyle(T.home).lineStyle(StrokeStyle(lineWidth: 1.4))
                        }
                        if let g = p.gridKW {
                            LineMark(x: .value(L("chart.time"), p.date), y: .value("kW", g), series: .value("s", "grid\(s)"))
                                .foregroundStyle(T.importC).lineStyle(StrokeStyle(lineWidth: 1.2, dash: [4, 3]))
                        }
                    }
                    RuleMark(y: .value("0", 0)).foregroundStyle(T.stroke)
                    if let hover {
                        RuleMark(x: .value(L("chart.time"), hover)).foregroundStyle(T.text2.opacity(0.5))
                            .lineStyle(StrokeStyle(lineWidth: 1, dash: [2, 3]))
                    }
                }
                .chartXScale(domain: day...dayEnd)
                .chartYScale(domain: -lim...lim)
                .chartXSelection(value: $hover)
                .chartXAxis { AxisMarks(values: .stride(by: .hour, count: 3)) { v in
                    AxisGridLine().foregroundStyle(T.stroke)
                    AxisValueLabel { if let d = v.as(Date.self) { Text(Clock.hh(d)).foregroundStyle(T.text3) } }
                } }
                .chartYAxis { AxisMarks(values: .stride(by: 3)) { _ in AxisGridLine().foregroundStyle(T.stroke); AxisValueLabel().foregroundStyle(T.text3) } }
                .frame(height: 220)
            }
            HStack(spacing: 14) {
                legend(T.solar, L("series.solar")); legend(T.home, L("series.home")); legend(T.importC, L("legend.gridSigned"))
                if sun?.sunrise != nil { legend(T.track, L("history.night")) }
                if gaps.contains(where: { $0.to - $0.from >= 900 }) { legend(T.warn.opacity(0.5), L("legend.missing")) }
            }
        }
        .card()
    }

    func legend(_ c: Color, _ t: String) -> some View {
        HStack(spacing: 5) { RoundedRectangle(cornerRadius: 2).fill(c).frame(width: 10, height: 3); Text(t).font(.system(size: 10)).foregroundStyle(T.text2) }
    }
}

// MARK: - Day: per panel

struct PanelDayCard: View {
    var panels: [HistoryDerived.PanelBar]
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            CardTitle(text: L("history.panels"))
            Chart(panels) { p in
                BarMark(x: .value(L("panels.col.panel"), p.label), y: .value("kWh", p.kWh), width: .fixed(14))
                    .foregroundStyle(by: .value(L("panels.group"), p.group))
                    .cornerRadius(2)
            }
            .chartXAxis { AxisMarks { _ in AxisValueLabel().foregroundStyle(T.text3).font(T.mono(8)) } }
            .chartYAxis { AxisMarks { _ in AxisGridLine().foregroundStyle(T.stroke); AxisValueLabel().foregroundStyle(T.text3) } }
            .chartLegend(position: .bottom, alignment: .leading)
            .frame(height: 170)
        }
        .card()
    }
}

// MARK: - Week / month / year bars

struct PeriodBarsCard: View {
    var d: HistoryDerived
    var period: HistoryPeriod
    var start: Date
    var end: Date
    var cal: Calendar
    @State private var hover: Date?

    var body: some View {
        let unit: Calendar.Component = period == .year ? .month : .day
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                CardTitle(text: period == .year ? L("history.monthlyBars") : L("history.dailyBars"))
                Spacer()
                if let hover, let r = d.report.rows.first(where: { key(hover) == $0.period }) {
                    Text(r.period + "  ☀︎ " + r.pvKWh.fixed(1) + "  ↑ " + r.exportedKWh.fixed(1) + "  ↓ " + r.importedKWh.fixed(1) + " kWh"
                         + (r.isPartial && period != .year ? "  *" : ""))
                        .font(T.mono(10)).foregroundStyle(T.text)
                }
            }
            Chart {
                ForEach(d.bars) { b in
                    BarMark(x: .value(L("history.period"), b.date, unit: unit), y: .value("kWh", b.kWh), width: .ratio(0.7))
                        .foregroundStyle(by: .value(L("chart.series"), b.series))
                        .opacity(b.partial ? 0.45 : 1)
                }
                ForEach(d.net) { n in
                    LineMark(x: .value(L("history.period"), n.date, unit: unit), y: .value("kWh", n.kWh), series: .value("s", "net"))
                        .foregroundStyle(T.text2).lineStyle(StrokeStyle(lineWidth: 1.4, dash: [4, 3]))
                        .symbol { Circle().fill(T.text2).frame(width: 4, height: 4) }
                }
                ForEach(d.expected) { e in
                    PointMark(x: .value(L("history.period"), e.date, unit: unit), y: .value("kWh", e.kWh))
                        .symbol(.circle).symbolSize(18).foregroundStyle(T.solarBright.opacity(0.9))
                }
            }
            .chartForegroundStyleScale(["solarHome": T.solar, "solarGrid": T.export, "gridHome": T.importC])
            .chartLegend(.hidden)
            .chartXScale(domain: start...end)
            .chartXSelection(value: $hover)
            .chartXAxis {
                AxisMarks(values: .stride(by: unit, count: period == .month ? 5 : 1)) { v in
                    AxisValueLabel(centered: true) {
                        if let dt = v.as(Date.self) {
                            Text(dt.formatted(period == .year
                                ? Date.FormatStyle(locale: uiLocale, calendar: cal, timeZone: cal.timeZone).month(.abbreviated)
                                : Date.FormatStyle(locale: uiLocale, calendar: cal, timeZone: cal.timeZone).month(.defaultDigits).day()))
                                .foregroundStyle(T.text3)
                        }
                    }
                }
            }
            .chartYAxis { AxisMarks { _ in AxisGridLine().foregroundStyle(T.stroke); AxisValueLabel().foregroundStyle(T.text3) } }
            .frame(height: 240)
            HStack(spacing: 14) {
                dot(T.solar, L("legend.solarHome")); dot(T.export, L("legend.solarGrid")); dot(T.importC, L("legend.gridHome"))
                HStack(spacing: 5) {
                    Path { $0.move(to: .zero); $0.addLine(to: CGPoint(x: 14, y: 0)) }
                        .stroke(T.text2, style: StrokeStyle(lineWidth: 2, dash: [3, 2])).frame(width: 14, height: 2)
                    Text(L("history.netLine")).font(.system(size: 10)).foregroundStyle(T.text2)
                }
                if !d.expected.isEmpty {
                    HStack(spacing: 5) { Circle().fill(T.solarBright).frame(width: 6, height: 6); Text(L("history.expected")).font(.system(size: 10)).foregroundStyle(T.text2) }
                        .help(L("history.expected.help"))
                }
            }
        }
        .card()
    }

    func key(_ d: Date) -> String {
        let c = cal.dateComponents([.year, .month, .day], from: d)
        return period == .year ? String(format: "%04d-%02d", c.year ?? 0, c.month ?? 0)
                               : String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    func dot(_ c: Color, _ t: String) -> some View {
        HStack(spacing: 5) { RoundedRectangle(cornerRadius: 2).fill(c).frame(width: 9, height: 9); Text(t).font(.system(size: 10)).foregroundStyle(T.text2) }
    }
}

struct CumulativeCard: View {
    var points: [HistoryDerived.NetPoint]
    var start: Date
    var end: Date
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            CardTitle(text: L("history.cumulative"))
            Chart(points) { p in
                AreaMark(x: .value(L("history.period"), p.date, unit: .month), y: .value("kWh", p.kWh))
                    .foregroundStyle(LinearGradient(colors: [T.solar.opacity(0.35), T.solar.opacity(0.02)], startPoint: .top, endPoint: .bottom))
                LineMark(x: .value(L("history.period"), p.date, unit: .month), y: .value("kWh", p.kWh))
                    .foregroundStyle(T.solar).symbol(.circle)
            }
            .chartYAxis { AxisMarks { _ in AxisGridLine().foregroundStyle(T.stroke); AxisValueLabel().foregroundStyle(T.text3) } }
            .chartXAxis { AxisMarks(values: .stride(by: .month)) { _ in AxisValueLabel(format: .dateTime.month(.abbreviated), centered: true).foregroundStyle(T.text3) } }
            .chartXScale(domain: start...end)
            .chartYScale(domain: 0...max(1, (points.last?.kWh ?? 0) * 1.1))
            .frame(height: 140)
        }
        .card()
    }
}

// MARK: - Table

struct HistoryTable: View {
    var rows: [APIEnergy]
    var period: HistoryPeriod

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            CardTitle(text: L("history.table"))
            if rows.isEmpty {
                Text(L("chart.empty")).font(.caption).foregroundStyle(T.text3)
            } else {
                Grid(alignment: .trailing, horizontalSpacing: 18, verticalSpacing: 6) {
                    GridRow {
                        ForEach([period == .day ? L("history.hour") : L("history.period"), L("series.solar"), L("series.home"), L("history.total.imported"),
                                 L("history.total.exported"), L("balance.net"), L("gauge.selfSufficiency")], id: \.self) {
                            Text($0).font(.system(size: 10, weight: .semibold)).foregroundStyle(T.text3)
                        }
                    }
                    Divider().overlay(T.stroke).gridCellUnsizedAxes(.horizontal)
                    ForEach(period == .day ? rows : rows.reversed()) { r in
                        GridRow {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(r.period)
                                if period != .day, period != .year, r.isPartial {
                                    if let from = r.dataFrom {
                                        Text(String(format: L("history.partialFrom"), Clock.hm(Date(timeIntervalSince1970: TimeInterval(from)))))
                                            .font(.system(size: 9)).foregroundStyle(T.warn)
                                    } else {
                                        Text(L("history.partial")).font(.system(size: 9)).foregroundStyle(T.warn)
                                    }
                                }
                                if let g = r.gapMinutes, g >= 15 {
                                    Text(String(format: L("history.gapMinutes"), g)).font(.system(size: 9)).foregroundStyle(T.text3)
                                }
                            }
                            .gridColumnAlignment(.leading)
                            Text(r.pvKWh.fixed(period == .day ? 2 : 1)); Text(r.loadKWh.fixed(period == .day ? 2 : 1))
                            Text(r.importedKWh.fixed(period == .day ? 2 : 1)); Text(r.exportedKWh.fixed(period == .day ? 2 : 1))
                            Text(EnergyRatios.netGrid(r).signedFixed1).foregroundStyle(EnergyRatios.netGrid(r) > 0 ? T.importC : T.export)
                            Text(EnergyRatios.selfSufficiency(r).map { $0.percent + (r.isPartial && period != .day ? "*" : "") } ?? "—")
                                .foregroundStyle(r.isPartial ? T.text3 : T.text)
                        }
                        .font(T.mono(11)).foregroundStyle(T.text)
                    }
                }
            }
        }
        .card()
    }
}

// MARK: - Calendar popover

/// Picks a day, a week (whole row), a month or a year. Days with data get a dot (hollow when the
/// day is partial); days without data and future days are disabled.
struct HistoryCalendarPicker: View {
    @Environment(AppModel.self) private var model
    var period: HistoryPeriod
    var selection: Date
    var cal: Calendar
    var onPick: (Date) -> Void

    @State private var shown = Date()     // month (day/week) or year (month) on display
    @State private var days: [String: Bool] = [:]   // day → partial
    @State private var months: Set<String> = []
    @State private var years: [String] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            switch period {
            case .day, .week: monthGrid
            case .month: monthPicker
            case .year: yearList
            }
            if period == .day || period == .week {
                HStack(spacing: 12) {
                    HStack(spacing: 4) { Circle().fill(T.solar).frame(width: 5, height: 5); Text(L("history.cal.data")) }
                    HStack(spacing: 4) { Circle().strokeBorder(T.solar, lineWidth: 1).frame(width: 6, height: 6); Text(L("history.cal.partial")) }
                }
                .font(.system(size: 10)).foregroundStyle(T.text3)
            }
        }
        .padding(14)
        .frame(width: 300)
        .onAppear { shown = selection }
        .task(id: fetchKey) { await fetch() }
    }

    private var fetchKey: String { period.rawValue + dayKey(shown, cal) }

    private func fetch() async {
        let c = model.client()
        switch period {
        case .day, .week:
            let m = cal.dateInterval(of: .month, for: shown)!
            let from = cal.date(byAdding: .day, value: -7, to: m.start)!, to = cal.date(byAdding: .day, value: 8, to: m.end)!
            if let rows = try? await c.energy(period: "day", from: dayKey(from, cal), to: dayKey(to, cal)) {
                days = Dictionary(rows.filter { $0.pvKWh > 0 || $0.importedKWh > 0 || $0.dataFrom != nil }.map { ($0.period, $0.isPartial) },
                                  uniquingKeysWith: { a, _ in a })
            }
        case .month:
            let y = cal.component(.year, from: shown)
            if let rows = try? await c.energy(period: "month", from: String(format: "%04d-01-01", y), to: String(format: "%04d-01-01", y + 1)) {
                months = Set(rows.filter { $0.pvKWh > 0 || $0.importedKWh > 0 }.map(\.period))
            }
        case .year:
            if let rows = try? await c.energy(period: "year") { years = rows.map(\.period).sorted(by: >) }
        }
    }

    // Day / week

    private var monthGrid: some View {
        let month = cal.dateInterval(of: .month, for: shown)!
        let gridStart = cal.dateInterval(of: .weekOfYear, for: month.start)!.start
        let weeks = (0..<6).map { w in (0..<7).map { cal.date(byAdding: .day, value: w * 7 + $0, to: gridStart)! } }
            .filter { $0.first! < month.end }
        let symbols = (0..<7).map { i in cal.veryShortStandaloneWeekdaySymbols[(cal.firstWeekday - 1 + i) % 7] }
        let today = cal.startOfDay(for: Date())
        return VStack(spacing: 6) {
            HStack {
                Button { shift(-1, .month) } label: { Image(systemName: "chevron.left") }.buttonStyle(.borderless)
                Spacer()
                Text(month.start.formatted(Date.FormatStyle(locale: uiLocale, calendar: cal, timeZone: cal.timeZone).year().month(.wide)))
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                Button { shift(1, .month) } label: { Image(systemName: "chevron.right") }.buttonStyle(.borderless)
                    .disabled(month.end > today)
            }
            HStack(spacing: 0) {
                ForEach(Array(symbols.enumerated()), id: \.offset) { Text($0.element).font(.system(size: 10)).foregroundStyle(T.text3).frame(maxWidth: .infinity) }
            }
            ForEach(Array(weeks.enumerated()), id: \.offset) { _, week in
                let weekSelected = period == .week && cal.isDate(week[0], equalTo: selection, toGranularity: .weekOfYear)
                HStack(spacing: 0) {
                    ForEach(week, id: \.self) { d in dayCell(d, inMonth: cal.isDate(d, equalTo: month.start, toGranularity: .month), today: today) }
                }
                .background(RoundedRectangle(cornerRadius: 7).fill(weekSelected ? T.home.opacity(0.2) : .clear))
            }
        }
    }

    private func dayCell(_ d: Date, inMonth: Bool, today: Date) -> some View {
        let k = dayKey(d, cal)
        let partial = days[k]
        let enabled = d <= today && (partial != nil || cal.isDate(d, inSameDayAs: today))
        let selected = period == .day && cal.isDate(d, inSameDayAs: selection)
        return Button { onPick(d) } label: {
            VStack(spacing: 2) {
                Text("\(cal.component(.day, from: d))").font(.system(size: 12, weight: selected ? .bold : .regular)).monospacedDigit()
                    .foregroundStyle(selected ? Color.white : enabled ? (inMonth ? T.text : T.text3) : T.text3.opacity(0.5))
                Group {
                    if let partial {
                        if partial { Circle().strokeBorder(T.solar, lineWidth: 1) } else { Circle().fill(T.solar) }
                    } else { Color.clear }
                }
                .frame(width: 5, height: 5)
            }
            .frame(maxWidth: .infinity, minHeight: 30)
            .background(RoundedRectangle(cornerRadius: 7).fill(selected ? T.home : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
    }

    // Month

    private var monthPicker: some View {
        let year = cal.dateInterval(of: .year, for: shown)!
        let now = Date()
        return VStack(spacing: 8) {
            HStack {
                Button { shift(-1, .year) } label: { Image(systemName: "chevron.left") }.buttonStyle(.borderless)
                Spacer()
                Text(year.start.formatted(Date.FormatStyle(locale: uiLocale, calendar: cal, timeZone: cal.timeZone).year())).font(.system(size: 13, weight: .semibold))
                Spacer()
                Button { shift(1, .year) } label: { Image(systemName: "chevron.right") }.buttonStyle(.borderless)
                    .disabled(year.end > now)
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 3), spacing: 6) {
                ForEach(0..<12, id: \.self) { i in
                    let m = cal.date(byAdding: .month, value: i, to: year.start)!
                    let k = String(dayKey(m, cal).prefix(7))
                    let enabled = m <= now && (months.contains(k) || cal.isDate(m, equalTo: now, toGranularity: .month))
                    let selected = cal.isDate(m, equalTo: selection, toGranularity: .month)
                    Button { onPick(m) } label: {
                        VStack(spacing: 2) {
                            Text(m.formatted(Date.FormatStyle(locale: uiLocale, calendar: cal, timeZone: cal.timeZone).month(.abbreviated)))
                                .font(.system(size: 12, weight: selected ? .bold : .regular))
                            Circle().fill(months.contains(k) ? T.solar : .clear).frame(width: 5, height: 5)
                        }
                        .foregroundStyle(selected ? Color.white : enabled ? T.text : T.text3.opacity(0.5))
                        .frame(maxWidth: .infinity, minHeight: 36)
                        .background(RoundedRectangle(cornerRadius: 7).fill(selected ? T.home : T.track.opacity(0.25)))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).disabled(!enabled)
                }
            }
        }
    }

    // Year

    private var yearList: some View {
        let current = String(cal.component(.year, from: Date()))
        let list = years.contains(current) ? years : [current] + years
        return VStack(alignment: .leading, spacing: 4) {
            ForEach(list, id: \.self) { y in
                let selected = String(cal.component(.year, from: selection)) == y
                Button {
                    if let d = cal.date(from: DateComponents(year: Int(y), month: 1, day: 1)) { onPick(d) }
                } label: {
                    HStack {
                        Text(y).font(.system(size: 13, weight: selected ? .bold : .regular)).monospacedDigit()
                        Spacer()
                        if selected { Image(systemName: "checkmark").font(.system(size: 11)) }
                    }
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .background(RoundedRectangle(cornerRadius: 7).fill(selected ? T.home.opacity(0.2) : .clear))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func shift(_ n: Int, _ c: Calendar.Component) {
        if let d = cal.date(byAdding: c, value: n, to: shown) { shown = d }
    }
}
