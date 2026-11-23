import Foundation

/// Alerts travel through the database and the API as a stable code plus parameters.
/// Only front ends turn them into words, so every client can show its own language.
public struct AlertEvent: Sendable, Equatable, Codable {
    public enum Code: String, Sendable, Codable, CaseIterable {
        case panelSilent = "panel.silent"
        case panelLowOutput = "panel.low_output"
        case gatewayOffline = "gateway.offline"
        case gatewayFlashWear = "gateway.flash_wear"
        /// The gateway presented a certificate other than the pinned one (params: expected, actual — 16-char prefixes).
        case gatewayCertificate = "gateway.certificate_mismatch"
    }
    public enum Level: String, Sendable, Codable { case info, warning, critical }

    public var code: Code
    public var level: Level
    public var deviceSerial: String?
    /// e.g. ["panel": "B6", "minutes": "47"] or ["panel": "C3", "percent": "62", "threshold": "70"]
    public var params: [String: String]
    public var raisedAt: Date
    public var resolvedAt: Date?

    public init(code: Code, level: Level, deviceSerial: String? = nil, params: [String: String] = [:],
                raisedAt: Date = Date(), resolvedAt: Date? = nil) {
        self.code = code; self.level = level; self.deviceSerial = deviceSerial
        self.params = params; self.raisedAt = raisedAt; self.resolvedAt = resolvedAt
    }

    /// Localized message from the String Catalog in this package.
    /// `locale` picks the language (zh-Hans, en, ...); unsupported languages fall back to zh-Hans.
    public func message(locale: Locale = .current) -> String {
        let p = params
        let bundle = Self.localizationBundle(for: locale)
        switch code {
        case .panelSilent:
            return String(localized: "alert.panel.silent \(p["panel"] ?? "?") \(Int(p["minutes"] ?? "") ?? 0)",
                          bundle: bundle, locale: locale)
        case .panelLowOutput:
            return String(localized: "alert.panel.low_output \(p["panel"] ?? "?") \(Int(p["percent"] ?? "") ?? 0) \(Int(p["threshold"] ?? "") ?? 0)",
                          bundle: bundle, locale: locale)
        case .gatewayOffline:
            return String(localized: "alert.gateway.offline \(Int(p["minutes"] ?? "") ?? 0)",
                          bundle: bundle, locale: locale)
        case .gatewayFlashWear:
            return String(localized: "alert.gateway.flash_wear \(Int(p["percent"] ?? "") ?? 0)",
                          bundle: bundle, locale: locale)
        case .gatewayCertificate:
            return String(localized: "alert.gateway.certificate_mismatch \(p["expected"] ?? "?") \(p["actual"] ?? "?")",
                          bundle: bundle, locale: locale)
        }
    }

    /// Languages the String Catalog ships, e.g. ["en", "zh-Hans"].
    public static var supportedLanguages: [String] {
        Bundle.module.localizations.filter { $0 != "Base" }.sorted()
    }

    /// `String(localized:bundle:locale:)` only uses `locale` for formatting; the language comes
    /// from the bundle. So resolve the matching .lproj inside the module bundle explicitly.
    static func localizationBundle(for locale: Locale) -> Bundle {
        let wanted = locale.identifier(.bcp47)
        let match = Bundle.preferredLocalizations(from: Bundle.module.localizations,
                                                  forPreferences: [wanted]).first
        if let match, let path = Bundle.module.path(forResource: match, ofType: "lproj"),
           let lproj = Bundle(path: path) {
            return lproj
        }
        return .module
    }
}
