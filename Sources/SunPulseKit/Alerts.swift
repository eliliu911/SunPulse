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
        /// The app cannot reach sunpulsed (params: minutes). Raised by the app itself.
        case serviceStopped = "service.stopped"
        /// A meter's readings stopped changing (params: meter = production | consumption, minutes).
        case meterStale = "meter.stale"
        /// Heat sink this many °C above the facing's median (params: panel, delta, readings).
        case panelHotspot = "panel.hotspot"
        /// The gateway's uptime reset this often in 24 h (params: count).
        case gatewayReboots = "gateway.reboots"
        /// Flash storage use (params: percent).
        case gatewayFlashFull = "gateway.flash_full"
        /// Grid import at night (params: kw, minutes).
        case nightImport = "consumption.night_import"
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
            if let count = p["count"] {
                // Site-level: panels silent together (a gateway-side data gap); named while they are few.
                if let names = p["panels"] {
                    return String(localized: "alert.panel.silent_some \(Int(count) ?? 0) \(Int(p["total"] ?? "") ?? 0) \(Int(p["minutes"] ?? "") ?? 0) \(names)",
                                  bundle: bundle, locale: locale)
                }
                return String(localized: "alert.panel.silent_many \(Int(count) ?? 0) \(Int(p["total"] ?? "") ?? 0) \(Int(p["minutes"] ?? "") ?? 0)",
                              bundle: bundle, locale: locale)
            }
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
        case .serviceStopped:
            return String(localized: "alert.service.stopped \(p["minutes"] ?? "?")", bundle: bundle, locale: locale)
        case .meterStale:
            let meter = p["meter"] == "production" ? String(localized: "alert.meter.production", bundle: bundle, locale: locale)
                : String(localized: "alert.meter.consumption", bundle: bundle, locale: locale)
            return String(localized: "alert.meter.stale \(meter) \(p["minutes"] ?? "?")", bundle: bundle, locale: locale)
        case .panelHotspot:
            return String(localized: "alert.panel.hotspot \(p["panel"] ?? "?") \(p["delta"] ?? "?") \(p["readings"] ?? "?")",
                          bundle: bundle, locale: locale)
        case .gatewayReboots:
            return String(localized: "alert.gateway.reboots \(p["count"] ?? "?")", bundle: bundle, locale: locale)
        case .gatewayFlashFull:
            return String(localized: "alert.gateway.flash_full \(p["percent"] ?? "?")", bundle: bundle, locale: locale)
        case .nightImport:
            return String(localized: "alert.consumption.night_import \(p["kw"] ?? "?") \(p["minutes"] ?? "?")",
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
