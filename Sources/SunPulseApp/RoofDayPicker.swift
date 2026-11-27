import SwiftUI
import SunPulseClient

/// Day control in the roof replay bar: ‹ previous day, "11月26日 周四 ⌃⌄" (borderless, opens a
/// month calendar), next day ›. Only today and past days with per-panel data can be chosen.
struct ReplayDayPicker: View {
    var days: ReplayDays
    /// `YYYY-MM-DD` shown (today when live).
    var selected: String
    var loading: Bool
    var select: (String) -> Void
    /// Re-reads which days have data (when the calendar opens).
    var refresh: () -> Void
    @State private var open = false

    var body: some View {
        GlassGroup(spacing: 6) { HStack(spacing: 4) {
            Button { if let d = days.previous(before: selected) { select(d) } } label: { Image(systemName: "chevron.left") }
                .transportButton(tint: T.solar, prominent: false)
                .disabled(days.previous(before: selected) == nil)
                .help(L("roof.day.previous"))
            Button { refresh(); open.toggle() } label: {
                HStack(spacing: 4) {
                    if loading { ProgressView().controlSize(.mini) }
                    Text(Self.title(selected, today: days.today)).monospacedDigit()
                    Image(systemName: "chevron.up.chevron.down").font(.system(size: 9, weight: .semibold))
                }
                .fontWeight(.semibold)
                .foregroundStyle(T.text)
                .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .fixedSize()
            .help(L("roof.day.pick"))
            .accessibilityLabel(L("roof.day.pick"))
            .accessibilityValue(Text(Self.title(selected, today: days.today)))
            .popover(isPresented: $open, arrowEdge: .bottom) {
                ReplayCalendar(days: days, selected: selected) { d in open = false; select(d) }
                    .padding(12)
            }
            Button { if let d = days.next(after: selected) { select(d) } } label: { Image(systemName: "chevron.right") }
                .transportButton(tint: T.solar, prominent: false)
                .disabled(days.next(after: selected) == nil)
                .help(L("roof.day.next"))
        } }
    }

    /// "11月26日 周四" / "Thu, Nov 26"; today reads "今天" / "Today".
    static func title(_ day: String, today: String) -> String {
        if day == today { return L("roof.day.today") }
        guard let d = ReplayDays.start(of: day) else { return day }
        let f = DateFormatter()
        f.locale = uiLocale
        f.setLocalizedDateFormatFromTemplate("MMMdEEE")
        return f.string(from: d)
    }
}

/// Month grid: days without data, before the first recorded day or in the future are greyed and
/// cannot be chosen; today has a ring, the shown day a filled circle.
struct ReplayCalendar: View {
    var days: ReplayDays
    var selected: String
    var choose: (String) -> Void
    @State private var month: Date = .distantPast

    private var cal: Calendar { var c = Calendar(identifier: .gregorian); c.locale = uiLocale; return c }
    private func monthStart(_ d: Date) -> Date { cal.date(from: cal.dateComponents([.year, .month], from: d)) ?? d }
    private var firstMonth: Date { monthStart(ReplayDays.start(of: days.first) ?? Date()) }
    private var lastMonth: Date { monthStart(ReplayDays.start(of: days.today) ?? Date()) }

    var body: some View {
        let m = month == .distantPast ? monthStart(ReplayDays.start(of: selected) ?? Date()) : month
        VStack(spacing: 8) {
            HStack {
                Text(Self.monthTitle(m)).font(.system(size: 13, weight: .semibold))
                Spacer()
                Button { month = cal.date(byAdding: .month, value: -1, to: m) ?? m } label: { Image(systemName: "chevron.left") }
                    .buttonStyle(.borderless).disabled(m <= firstMonth)
                    .help(L("roof.day.prevMonth"))
                Button { month = cal.date(byAdding: .month, value: 1, to: m) ?? m } label: { Image(systemName: "chevron.right") }
                    .buttonStyle(.borderless).disabled(m >= lastMonth)
                    .help(L("roof.day.nextMonth"))
            }
            let symbols = Array(cal.veryShortStandaloneWeekdaySymbols[(cal.firstWeekday - 1)...]
                                + cal.veryShortStandaloneWeekdaySymbols[..<(cal.firstWeekday - 1)])
            let lead = (cal.component(.weekday, from: m) - cal.firstWeekday + 7) % 7
            let count = cal.range(of: .day, in: .month, for: m)?.count ?? 30
            Grid(horizontalSpacing: 2, verticalSpacing: 2) {
                GridRow { ForEach(symbols.indices, id: \.self) { Text(symbols[$0]).font(.system(size: 10)).foregroundStyle(T.text3).frame(width: 28) } }
                ForEach(0..<((lead + count + 6) / 7), id: \.self) { row in
                    GridRow {
                        ForEach(0..<7, id: \.self) { col in
                            let n = row * 7 + col - lead + 1
                            if n >= 1 && n <= count, let date = cal.date(byAdding: .day, value: n - 1, to: m) {
                                cell(LocalDay.string(date), n)
                            } else {
                                Color.clear.frame(width: 28, height: 26)
                            }
                        }
                    }
                }
            }
            HStack(spacing: 10) {
                Text(L("roof.day.note")).font(.system(size: 10)).foregroundStyle(T.text3)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Button(L("roof.day.today")) { choose(days.today) }.buttonStyle(.borderless).font(.system(size: 11, weight: .semibold))
            }
            .frame(width: 7 * 28 + 12)
        }
        .onAppear { month = monthStart(ReplayDays.start(of: selected) ?? Date()) }
    }

    func cell(_ day: String, _ n: Int) -> some View {
        let on = days.isSelectable(day), isSel = day == selected, isToday = day == days.today
        return Button { choose(day) } label: {
            Text("\(n)").font(.system(size: 12, weight: isSel || isToday ? .semibold : .regular)).monospacedDigit()
                .foregroundStyle(isSel ? Color.white : on ? T.text : T.text3.opacity(0.55))
                .frame(width: 28, height: 26)
                .background(Circle().fill(isSel ? T.solar : .clear).frame(width: 24, height: 24))
                .overlay(Circle().strokeBorder(isToday && !isSel ? T.solar : .clear, lineWidth: 1).frame(width: 24, height: 24))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!on)
        .accessibilityLabel(ReplayDayPicker.title(day, today: days.today))
        .help(on ? "" : L("roof.day.noData"))
    }

    static func monthTitle(_ d: Date) -> String {
        let f = DateFormatter(); f.locale = uiLocale; f.setLocalizedDateFormatFromTemplate("yMMMM")
        return f.string(from: d)
    }
}
