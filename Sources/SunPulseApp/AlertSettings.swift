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
        Section {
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
            LabeledContent(L("alerts.settings.email"), value: L("alerts.settings.notAvailable"))
            LabeledContent(L("alerts.settings.webhook"), value: L("alerts.settings.reserved"))
        } header: {
            Text(L("alerts.settings.channels")).scrollAnchor("alerts")
        } footer: {
            Text(L("alerts.settings.channels.note")).frame(maxWidth: .infinity, alignment: .leading)
        }
        Section {
            Toggle(L("alerts.settings.dnd.on"), isOn: flag(K.dndOn) { $0.dndOn })
            timePicker(L("alerts.settings.dnd.start"), K.dndStart, prefs.dndStart).formRow(L("alerts.settings.dnd.start"))
                .disabled(!prefs.dndOn)
            timePicker(L("alerts.settings.dnd.end"), K.dndEnd, prefs.dndEnd).formRow(L("alerts.settings.dnd.end"))
                .disabled(!prefs.dndOn)
            Toggle(L("alerts.settings.dnd.critical"), isOn: flag(K.dndAllowCritical) { $0.dndAllowCritical }).disabled(!prefs.dndOn)
        } header: {
            Text(L("alerts.settings.dnd"))
        } footer: {
            Text(L("alerts.settings.dnd.note")).frame(maxWidth: .infinity, alignment: .leading)
        }
        ForEach(AlertRule.Category.allCases, id: \.self) { cat in
            Section {
                ForEach(AlertRule.all.filter { $0.category == cat }) { rule in
                    RuleRow(rule: rule, config: settings.alertRule(rule.id)) { c in
                        set(AlertRuleConfig.key(rule.id), SiteSettings.alertRuleJSON(c.clamped(for: rule)))
                    }
                }
            } header: {
                Text(L("alerts.settings.rules") + " · " + LD("alerts.category." + cat.rawValue))
                    .scrollAnchor(cat == .connection ? "alertRules" : cat.rawValue)
            } footer: {
                if cat == AlertRule.Category.allCases.last {
                    HStack(alignment: .firstTextBaseline) {
                        Text(L("alerts.settings.rules.note"))
                        Spacer()
                        Button(L("alerts.settings.rules.reset")) {
                            SiteStore.shared.set(Dictionary(uniqueKeysWithValues: AlertRule.ID.allCases.map { (AlertRuleConfig.key($0), String?.none) }))
                            revision += 1
                        }
                        .nativeButton()
                    }
                }
            }
        }
    }

    func timePicker(_ title: String, _ key: String, _ minutes: Int) -> some View {
        let cal = Calendar.current
        let base = cal.startOfDay(for: Date())
        return BorderlessDatePicker(title, selection: Binding(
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

/// One rule, as a System Settings row: name and level on the left; duration and threshold pop-up
/// menus and the switch on the right.
private struct RuleRow: View {
    var rule: AlertRule
    var config: AlertRuleConfig
    var save: (AlertRuleConfig) -> Void

    var body: some View {
        let soon = rule.availableFrom != nil
        LabeledContent {
            HStack(spacing: 10) {
                if let m = config.min {
                    Picker("", selection: Binding(get: { m }, set: { var c = config; c.min = $0; save(c) })) {
                        ForEach(Self.minuteOptions(m), id: \.self) { Text(String(format: L("alerts.settings.minutes"), Int($0))).tag($0) }
                    }
                    .labelsHidden().fixedSize().borderlessMenu()
                }
                if let v = config.value, let unit = rule.unit {
                    Picker("", selection: Binding(get: { v }, set: { var c = config; c.value = $0; save(c) })) {
                        ForEach(Self.valueOptions(v, unit), id: \.self) { Text(Self.valueText($0, unit)).tag($0) }
                    }
                    .labelsHidden().fixedSize().borderlessMenu()
                }
                Toggle("", isOn: Binding(get: { config.on }, set: { var c = config; c.on = $0; save(c) }))
                    .labelsHidden().toggleStyle(.switch)
            }
        } label: {
            HStack(spacing: 6) {
                Text(AlertPresentation.ruleName(rule.id.rawValue))
                LevelChip(level: rule.level.rawValue)
                if let v = rule.availableFrom { Soon(text: v) }
            }
            Text(LD("alerts.rule.help." + rule.id.rawValue)).lineLimit(2)
        }
        .disabled(soon)
        .opacity(soon ? 0.55 : 1)
    }

    static func minuteOptions(_ current: Double) -> [Double] {
        let base: [Double] = [1, 2, 3, 5, 10, 15, 20, 30, 45, 60, 90, 120, 180, 240, 360, 720, 1440]
        return base.contains(current) ? base : (base + [current]).sorted()
    }

    static func valueOptions(_ current: Double, _ u: AlertRule.Unit) -> [Double] {
        let base: [Double] = switch u {
        case .kW: stride(from: 0.5, through: 10, by: 0.5).map { $0 }
        case .count: Array(1...10).map(Double.init)
        case .celsius: Array(2...20).map(Double.init)
        default: stride(from: 5, through: 100, by: 5).map { $0 }
        }
        return base.contains(current) ? base : (base + [current]).sorted()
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
