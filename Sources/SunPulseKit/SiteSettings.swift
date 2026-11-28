import Foundation

/// Typed view of the `setting` table. Code defaults are neutral (no address, no rating, no
/// location); every site-specific value lives only in the user's database.
public struct SiteSettings: Equatable, Sendable {
    public enum Key {
        public static let host = "device.host"
        public static let username = "device.username"
        public static let certificateSHA256 = "device.certificateSHA256"
        /// Fingerprint the gateway presented last (recorded by sunpulsed / Test Connection), offered for pinning.
        public static let observedCertificateSHA256 = "device.observedCertificateSHA256"
        public static let legacyHost = "device.legacyHost"
        public static let ratedKW = "site.ratedKW"
        public static let latitude = "site.latitude"
        public static let longitude = "site.longitude"
        public static let timeZone = "site.timeZone"
        /// Where the coordinates came from: drawings | city | gps | manual (shown next to them).
        public static let locationSource = "site.locationSource"
        /// The house's rotation from the drawn (cardinal) layout, degrees clockwise (e.g. measured on satellite imagery).
        public static let roofAzimuthOffset = "roof.azimuthOffsetDeg"
        /// City picked in Settings › 位置 (display name), when the source is "city".
        public static let locationCity = "site.locationCity"
        /// Panel nameplate in W (per panel), for "% of nameplate".
        public static let panelNameplateW = "panels.nameplateW"
        public static let panelModel = "panels.model"
        public static let importedSeed = "migrated.siteSeed"
        public static let liveInterval = "poll.liveSeconds"
        public static let deviceInterval = "poll.deviceSeconds"
        public static let gatewayInterval = "poll.gatewaySeconds"
        public static let requestTimeout = "poll.timeoutSeconds"
        /// Longest wait between reachability probes while the gateway is down (minutes, 2–5).
        public static let probeCapMinutes = "poll.probeCapMinutes"
        public static let apiPort = "api.port"
        public static let panelLowPercent = "panels.lowPercent"
        public static let panelAlertMinutes = "panels.alertMinutes"
        /// Roof thermal view: a panel this many °C above the median at the same moment is a hot spot.
        public static let hotspotDeltaC = "panels.hotspotDeltaC"
        public static let pendingGroupSplit = "groups.pendingSplit"
        public static let refreshSeconds = "app.refreshSeconds"
        public static let appearance = "app.appearance"
        /// Icon-only sidebar ("1") — a viewer preference of the app window.
        public static let sidebarCompact = "app.sidebarCompact"
        /// "0" turns off installing new local builds by themselves while the app is idle (default on).
        public static let autoInstallUpdates = "app.autoInstallUpdates"
        public static let updateSource = "app.updateSource"
        /// "0" keeps the Dock icon while the main window is closed (default: menu bar only).
        public static let hideDockWhenClosed = "app.hideDockWhenClosed"
        public static let passwordSet = "secret.passwordSet"
        public static let tokenSet = "secret.tokenSet"
        public static let importedConfig = "migrated.configJSON"
        public static let importedApp = "migrated.appDefaults"
        /// Menu bar prefs are stored under "menuBar.<key>".
        public static func menuBar(_ k: String) -> String { "menuBar." + k }
    }

    public enum Defaults {
        /// SunPower's documented installer account name (same on every PVS6), only a suggestion.
        public static let username = "ssm_owner"
        /// Gentle on the PVS6 (SunStrong warns that frequent queries overload its CPU): live power
        /// every 20 s, inverters / meters every 5 minutes (the PVS6 refreshes meter data about every
        /// 5 minutes anyway), system info and the health record hourly.
        public static let liveInterval = 20.0
        public static let deviceInterval = 300.0
        public static let gatewayInterval = 3600.0
        public static let requestTimeout = 30.0
        public static let probeCapMinutes = 5
        public static let apiPort = 8787
        public static let panelLowPercent = 30.0
        public static let panelAlertMinutes = 30.0
        public static let hotspotDeltaC = 8.0
        public static let refreshSeconds = 10.0
        /// Older builds stored 6.0 kW as the default rating; that value is not a user choice.
        public static let legacyRatedKW = 6.0
    }

    /// Fastest allowed polling and the Settings menu choices.
    public enum Limits {
        public static let liveMin = 15.0
        public static let deviceMin = 300.0
        public static let gatewayMin = 3600.0
        public static let probeCapMinutes = 2...5
        public static let liveOptions: [Double] = [15, 20, 30, 60]
        public static let deviceOptions: [Double] = [300, 600, 900]
    }

    /// 0.11.4 migration: stored polling values faster than the new defaults are dropped (back to the
    /// default); slower ones are kept. Key → new default.
    public static let pollMigration: [(key: String, newDefault: Double)] = [
        (Key.liveInterval, Defaults.liveInterval), (Key.deviceInterval, Defaults.deviceInterval),
        (Key.gatewayInterval, Defaults.gatewayInterval), (Key.probeCapMinutes, Double(Defaults.probeCapMinutes)),
    ]

    public var values: [String: String]
    public init(_ values: [String: String] = [:]) { self.values = values }

    public subscript(key: String) -> String? { values[key].flatMap { $0.isEmpty ? nil : $0 } }
    public func double(_ key: String) -> Double? { self[key].flatMap(Double.init).flatMap { $0.isFinite ? $0 : nil } }
    public func int(_ key: String) -> Int? { self[key].flatMap { Int($0) } }
    public func bool(_ key: String) -> Bool? { self[key].map { $0 == "1" || $0 == "true" } }

    public var host: String? { self[Key.host] }
    public var username: String { self[Key.username] ?? Defaults.username }
    /// nil = not set (front ends show an estimate from the observed maximum).
    public var ratedKW: Double? { double(Key.ratedKW).flatMap { $0 > 0 ? $0 : nil } }
    public var latitude: Double? { double(Key.latitude).flatMap { abs($0) <= 90 ? $0 : nil } }
    public var longitude: Double? { double(Key.longitude).flatMap { abs($0) <= 180 ? $0 : nil } }
    /// Added to every array's drawn azimuth (180 / 270 / 90 / 0); 0 when unset, at most ±45°.
    public var roofAzimuthOffset: Double { double(Key.roofAzimuthOffset).map { min(max($0, -45), 45) } ?? 0 }
    public var liveInterval: Double { double(Key.liveInterval).map { max($0, Limits.liveMin) } ?? Defaults.liveInterval }
    public var deviceInterval: Double { double(Key.deviceInterval).map { max($0, Limits.deviceMin) } ?? Defaults.deviceInterval }
    public var gatewayInterval: Double { double(Key.gatewayInterval).map { max($0, Limits.gatewayMin) } ?? Defaults.gatewayInterval }
    public var requestTimeout: Double { double(Key.requestTimeout).map { min(max($0, 5), 120) } ?? Defaults.requestTimeout }
    public var probeCapMinutes: Int {
        int(Key.probeCapMinutes).map { min(max($0, Limits.probeCapMinutes.lowerBound), Limits.probeCapMinutes.upperBound) }
            ?? Defaults.probeCapMinutes
    }
    public var apiPort: Int { int(Key.apiPort).flatMap { (1024...65535).contains($0) ? $0 : nil } ?? Defaults.apiPort }
    /// Low = this many percent below the facing's median: the panel-low alert rule's threshold.
    public var panelLowPercent: Double { 100 - (alertRule(.panelLow).value ?? 100 - Defaults.panelLowPercent) }
    /// Panel offline after this long without a report in daytime: the panel-offline rule's duration.
    public var panelAlertMinutes: Double { alertRule(.panelSilent).min ?? Defaults.panelAlertMinutes }
    /// The hot-spot threshold the roof view and the alert share: the `panel.hotspot` rule's value
    /// (which the legacy `panels.hotspotDeltaC` key seeds), clamped to the rule's 2–30 °C.
    public var hotspotDeltaC: Double { alertRule(.panelHotspot).value ?? Defaults.hotspotDeltaC }
    public var refreshSeconds: Double { double(Key.refreshSeconds) ?? Defaults.refreshSeconds }
    public var panelNameplateW: Double? { double(Key.panelNameplateW).flatMap { $0 > 0 ? $0 : nil } }
    public var timeZone: TimeZone? { self[Key.timeZone].flatMap(TimeZone.init(identifier:)) }
    public var hideDockWhenClosed: Bool { bool(Key.hideDockWhenClosed) ?? true }

    /// Device address and password both present.
    public var isConfigured: Bool { host != nil && bool(Key.passwordSet) == true }

    // MARK: Helpers

    /// Rating to use: the setting, else the observed maximum rounded up to 0.5 kW (at least 1 kW).
    public static func effectiveRatedKW(setting: Double?, observedMaxKW: Double?) -> (kW: Double, estimated: Bool) {
        if let setting, setting > 0 { return (setting, false) }
        let est = max(1, ((observedMaxKW ?? 0) * 2).rounded(.up) / 2)
        return (est, true)
    }

    /// Old app default (6.0 kW) or nonsense → not set.
    public static func importedRatedKW(_ stored: Double?) -> Double? {
        guard let stored, stored.isFinite, stored > 0, stored != Defaults.legacyRatedKW else { return nil }
        return stored
    }

    /// "7.848", "6", "6.5": up to 3 decimals, no trailing zeros.
    public static func formatKW(_ kW: Double) -> String {
        var s = String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), kW)
        while s.hasSuffix("0") { s.removeLast() }
        if s.hasSuffix(".") { s.removeLast() }
        return s
    }

    public static func text(_ d: Double) -> String { formatKW(d) }

    /// Coordinates keep 4 decimals (about 10 m); `text` would cut them to 3.
    public static func coordinateText(_ d: Double) -> String {
        var s = String(format: "%.4f", locale: Locale(identifier: "en_US_POSIX"), d)
        while s.hasSuffix("0") { s.removeLast() }
        if s.hasSuffix(".") { s.removeLast() }
        return s
    }

    /// config.json (earlier builds) → settings, for the one-time import.
    public static func fromLegacyConfig(_ obj: [String: Any]) -> [String: String?] {
        var out: [String: String?] = [:]
        func put(_ key: String, _ v: Any?) {
            switch v {
            case let s as String where !s.isEmpty: out[key] = s
            case let n as NSNumber: out[key] = text(n.doubleValue)
            default: break
            }
        }
        put(Key.host, obj["host"])
        put(Key.username, obj["username"])
        put(Key.certificateSHA256, obj["certificateSHA256"])
        put(Key.legacyHost, obj["legacyHost"])
        put(Key.timeZone, obj["timeZone"])
        put(Key.liveInterval, obj["liveInterval"])
        put(Key.deviceInterval, obj["deviceInterval"])
        put(Key.gatewayInterval, obj["gatewayInterval"])
        put(Key.requestTimeout, obj["requestTimeout"])
        put(Key.apiPort, obj["apiPort"])
        put(Key.panelLowPercent, obj["panelLowPercent"])
        put(Key.panelAlertMinutes, obj["panelAlertMinutes"])
        put(Key.latitude, obj["latitude"])
        put(Key.longitude, obj["longitude"])
        if let r = importedRatedKW((obj["ratedKW"] as? NSNumber)?.doubleValue) { out[Key.ratedKW] = text(r) }
        if let p = out[Key.apiPort] ?? nil, let d = Double(p) { out[Key.apiPort] = String(Int(d)) }
        out[Key.importedConfig] = "1"
        return out
    }
}
