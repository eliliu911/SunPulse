import SwiftUI
import SunPulseKit

/// Settings › 预警: channels, Do Not Disturb, and every rule's switch and threshold. All stored in
/// the settings table (sunpulsed reloads the rules on change).
struct AlertSettingsSection: View {
    @State private var revision = 0

    private var settings: SiteSettings { _ = revision; return SiteStore.shared.settings }
    private var prefs: AlertNotifyPrefs { settings.alertNotify }

    private func set(_ key: String, _ value: String?) { SiteStore.shared.set(key, value); revision += 1 }
    private func flag(_ key: String, _ get: @escaping (AlertNotifyPrefs) -> Bool) -> Binding<Bool> {
        Binding(get: { get(prefs) }, set: { set(key, $0 ? "1" : "0") })
    }

    private typealias K = AlertNotifyPrefs.Key

    var body: some View {
        Section(L("alerts.settings.channels")) {
            NotificationPermissionCard(compact: true)
            Toggle(L("alerts.settings.menuBar"), isOn: flag(K.menuBar) { $0.menuBar })
            Toggle(L("alerts.settings.system"), isOn: flag(K.system) { $0.system })
            Toggle(L("alerts.settings.sound"), isOn: flag(K.sound) { $0.sound }).disabled(!prefs.system)
            Toggle(L("alerts.settings.repeat"), isOn: flag(K.repeatCritical) { $0.repeatCritical }).disabled(!prefs.system)
            Toggle(L("alerts.settings.recovery"), isOn: flag(K.recovery) { $0.recovery }).disabled(!prefs.system)
            Toggle(isOn: .constant(false)) {
                HStack { Text(L("alerts.settings.dailySummary")); Soon(text: "0.9.2") }
            }
            .disabled(true)
            LabeledContent(L("alerts.settings.email")) { Text(L("alerts.settings.notAvailable")).foregroundStyle(T.text3) }
            LabeledContent(L("alerts.settings.webhook")) { Text(L("alerts.settings.reserved")).foregroundStyle(T.text3) }
            Text(L("alerts.settings.channels.note")).font(.caption).foregroundStyle(T.text3)
        }
        Section(L("alerts.settings.dnd")) {
            Toggle(L("alerts.settings.dnd.on"), isOn: flag(K.dndOn) { $0.dndOn })
            HStack {
                timePicker(L("alerts.settings.dnd.start"), K.dndStart, prefs.dndStart)
                timePicker(L("alerts.settings.dnd.end"), K.dndEnd, prefs.dndEnd)
            }
            .disabled(!prefs.dndOn)
            Toggle(L("alerts.settings.dnd.critical"), isOn: flag(K.dndAllowCritical) { $0.dndAllowCritical }).disabled(!prefs.dndOn)
            Text(L("alerts.settings.dnd.note")).font(.caption).foregroundStyle(T.text3)
        }
        Section(L("alerts.settings.rules")) {
            ForEach(AlertRule.Category.allCases, id: \.self) { cat in
                Text(LD("alerts.category." + cat.rawValue)).font(.system(size: 11, weight: .semibold)).foregroundStyle(T.text2)
                    .padding(.top, 4).id(cat == .connection ? "alertRules" : cat.rawValue)
                ForEach(AlertRule.all.filter { $0.category == cat }) { rule in
                    RuleRow(rule: rule, config: settings.alertRule(rule.id)) { c in
                        set(AlertRuleConfig.key(rule.id), SiteSettings.alertRuleJSON(c.clamped(for: rule)))
                    }
                }
            }
            Text(L("alerts.settings.rules.note")).font(.caption).foregroundStyle(T.text3)
            Button(L("alerts.settings.rules.reset")) {
                SiteStore.shared.set(Dictionary(uniqueKeysWithValues: AlertRule.ID.allCases.map { (AlertRuleConfig.key($0), String?.none) }))
                revision += 1
            }
        }
    }

    func timePicker(_ title: String, _ key: String, _ minutes: Int) -> some View {
        let cal = Calendar.current
        let base = cal.startOfDay(for: Date())
        return DatePicker(title, selection: Binding(
            get: { base.addingTimeInterval(TimeInterval(minutes * 60)) },
            set: { d in
                let c = cal.dateComponents([.hour, .minute], from: d)
                set(key, AlertNotifyPrefs.text((c.hour ?? 0) * 60 + (c.minute ?? 0)))
            }), displayedComponents: .hourAndMinute)
    }
}

private struct Soon: View {
    var text: String
    var body: some View {
        Text(text).font(.system(size: 9, weight: .semibold)).foregroundStyle(T.text2)
            .padding(.horizontal, 5).padding(.vertical, 1).background(Capsule().fill(T.text3.opacity(0.2)))
    }
}

/// One rule: switch, level, how long, threshold.
private struct RuleRow: View {
    var rule: AlertRule
    var config: AlertRuleConfig
    var save: (AlertRuleConfig) -> Void

    var body: some View {
        let soon = rule.availableFrom != nil
        HStack(spacing: 8) {
            Toggle("", isOn: Binding(get: { config.on }, set: { var c = config; c.on = $0; save(c) }))
                .labelsHidden().toggleStyle(.switch).controlSize(.mini)
            Text(AlertPresentation.ruleName(rule.id.rawValue)).lineLimit(1)
            LevelChip(level: rule.level.rawValue)
            if let v = rule.availableFrom { Soon(text: v) }
            Spacer(minLength: 8)
            if let m = config.min {
                Text(String(format: L("alerts.settings.minutes"), Int(m))).font(T.mono(11)).foregroundStyle(T.text2)
                Stepper("", value: Binding(get: { m }, set: { var c = config; c.min = $0; save(c) }),
                        in: 1...1440, step: m >= 60 ? 15 : 1).labelsHidden()
            }
            if let v = config.value, let unit = rule.unit {
                Text(Self.valueText(v, unit)).font(T.mono(11)).foregroundStyle(T.text2).padding(.leading, 6)
                Stepper("", value: Binding(get: { v }, set: { var c = config; c.value = $0; save(c) }), in: 0...100,
                        step: unit == .kW ? 0.5 : unit == .count || unit == .celsius ? 1 : 5).labelsHidden()
            }
        }
        .disabled(soon)
        .opacity(soon ? 0.55 : 1)
        .help(LD("alerts.rule.help." + rule.id.rawValue))
    }

    static func valueText(_ v: Double, _ u: AlertRule.Unit) -> String {
        switch u {
        case .percentOfMedian: String(format: L("alerts.unit.ofMedian"), Int(v))
        case .percentOfClearSky: String(format: L("alerts.unit.ofClearSky"), Int(v))
        case .percentOfMedianDay: String(format: L("alerts.unit.ofMedianDay"), Int(v))
        case .celsius: String(format: L("alerts.unit.celsius"), Int(v))
        case .count: String(format: L("alerts.unit.count"), Int(v))
        case .percent: String(format: L("alerts.unit.percent"), Int(v))
        case .kW: String(format: L("alerts.unit.kW"), v)
        }
    }
}

private struct LevelChip: View {
    var level: String
    var body: some View {
        Text(AlertPresentation.levelName(level)).font(.system(size: 9, weight: .semibold))
            .foregroundStyle(AlertPresentation.color(level))
            .padding(.horizontal, 5).padding(.vertical, 1)
            .background(Capsule().fill(AlertPresentation.color(level).opacity(0.14)))
    }
}
