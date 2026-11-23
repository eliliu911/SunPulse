import Foundation
import SunPulseKit

/// All user-facing text comes from this target's String Catalog (zh-Hans source, en).
func L(_ key: String.LocalizationValue) -> String { String(localized: key, bundle: .module) }

enum AppLanguage: String, CaseIterable, Identifiable {
    case system, zhHans = "zh-Hans", en
    var id: String { rawValue }

    var label: String {
        switch self {
        case .system: L("settings.language.system")
        case .zhHans: "简体中文"
        case .en: "English"
        }
    }

    /// Stored in the app's own `AppleLanguages`; takes effect on next launch.
    static var current: AppLanguage {
        (UserDefaults.standard.string(forKey: "SunPulseLanguageOverride")).flatMap(AppLanguage.init(rawValue:)) ?? .system
    }

    func apply() {
        if self == .system {
            UserDefaults.standard.removeObject(forKey: "AppleLanguages")
            UserDefaults.standard.removeObject(forKey: "SunPulseLanguageOverride")
        } else {
            UserDefaults.standard.set([rawValue], forKey: "AppleLanguages")
            UserDefaults.standard.set(rawValue, forKey: "SunPulseLanguageOverride")
        }
    }
}

/// Locale matching the language the UI is actually shown in (used for alert text from SunPulseKit).
var uiLocale: Locale { Locale(identifier: Bundle.module.preferredLocalizations.first ?? "zh-Hans") }

extension Double {
    var kW: String { formatted(.number.precision(.fractionLength(2))) + " kW" }
    var kWh: String { formatted(.number.precision(.fractionLength(1))) + " kWh" }
    var percent: String { formatted(.percent.precision(.fractionLength(0))) }
}
