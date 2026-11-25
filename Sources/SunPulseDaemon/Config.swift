import Foundation
import SunPulseKit

/// `~/Library/Application Support/SunPulse/config.json`. Never contains the PVS password (Keychain
/// service `app.sunpulse`, account `pvs`) or the API token (`api-token`, mode 0600).
public struct DaemonConfig: Codable, Sendable, Equatable {
    /// e.g. "https://192.168.1.10"
    public var host: String
    public var username: String = SiteSettings.Defaults.username
    public var liveInterval: Double = SiteSettings.Defaults.liveInterval
    public var deviceInterval: Double = SiteSettings.Defaults.deviceInterval
    public var gatewayInterval: Double = SiteSettings.Defaults.gatewayInterval
    public var requestTimeout: Double = 30
    /// Cap of the probe interval while the gateway is unreachable (seconds; settings table, 2–5 min).
    public var probeCap: Double = GatewayLink.defaultCap
    public var apiHost: String = "127.0.0.1"
    public var apiPort: Int = 8787
    /// SHA-256 of the gateway certificate. nil = trust on first use (the daemon logs the fingerprint).
    public var certificateSHA256: String?
    /// Defaults to `<config dir>/sunpulse.sqlite`.
    public var databasePath: String?
    /// IANA zone for daily/monthly energy; defaults to the Mac's zone.
    public var timeZone: String?
    /// panel.low_output when a panel is this many percent below the array median …
    public var panelLowPercent: Double = 30
    /// … for at least this long. Also the panel.silent threshold.
    public var panelAlertMinutes: Double = 30
    /// Array rating (kW DC); site PV above 5 % of it counts as daytime for panel status.
    public var ratedKW: Double = 0
    /// Rating used for the daylight threshold: `ratedKW`, or 1 kW while it is unknown (never 0,
    /// which would make every trickle of PV count as daytime).
    public var daylightRatedKW: Double { ratedKW > 0 ? ratedKW : 1 }
    /// Optional earlier gateway address (e.g. the PVS6's old LAN IP); only the inventory diagnostic
    /// tries it, with a 5 s timeout.
    public var legacyHost: String?
    /// Optional site location for sunrise / sunset (degrees, 2 decimals). Set by the app.
    public var latitude: Double?
    public var longitude: Double?
    /// Degrees added to every array azimuth (the house's measured rotation); from the settings table.
    public var roofAzimuthOffset: Double = 0
    /// Alert centre rules (switches and thresholds) from the settings table.
    public var alertRules: [AlertRule.ID: AlertRuleConfig] = DaemonConfig.alertRules(SiteSettings())

    public static func alertRules(_ s: SiteSettings) -> [AlertRule.ID: AlertRuleConfig] {
        Dictionary(uniqueKeysWithValues: AlertRule.ID.allCases.map { ($0, s.alertRule($0)) })
    }
    public func rule(_ id: AlertRule.ID) -> AlertRuleConfig { alertRules[id] ?? SiteSettings().alertRule(id) }

    public init(host: String) { self.host = host }

    enum CodingKeys: String, CodingKey {
        case host, username, liveInterval, deviceInterval, gatewayInterval, requestTimeout,
             apiHost, apiPort, certificateSHA256, databasePath, timeZone, panelLowPercent, panelAlertMinutes, ratedKW,
             legacyHost, latitude, longitude
    }

    /// Missing keys fall back to defaults, so a config can be as small as `{"host": "https://…"}`.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = DaemonConfig(host: "")
        host = try c.decode(String.self, forKey: .host)
        username = try c.decodeIfPresent(String.self, forKey: .username) ?? d.username
        liveInterval = try c.decodeIfPresent(Double.self, forKey: .liveInterval) ?? d.liveInterval
        deviceInterval = try c.decodeIfPresent(Double.self, forKey: .deviceInterval) ?? d.deviceInterval
        gatewayInterval = try c.decodeIfPresent(Double.self, forKey: .gatewayInterval) ?? d.gatewayInterval
        requestTimeout = try c.decodeIfPresent(Double.self, forKey: .requestTimeout) ?? d.requestTimeout
        apiHost = try c.decodeIfPresent(String.self, forKey: .apiHost) ?? d.apiHost
        apiPort = try c.decodeIfPresent(Int.self, forKey: .apiPort) ?? d.apiPort
        certificateSHA256 = try c.decodeIfPresent(String.self, forKey: .certificateSHA256)
        databasePath = try c.decodeIfPresent(String.self, forKey: .databasePath)
        timeZone = try c.decodeIfPresent(String.self, forKey: .timeZone)
        panelLowPercent = try c.decodeIfPresent(Double.self, forKey: .panelLowPercent) ?? d.panelLowPercent
        panelAlertMinutes = try c.decodeIfPresent(Double.self, forKey: .panelAlertMinutes) ?? d.panelAlertMinutes
        ratedKW = SiteSettings.importedRatedKW(try c.decodeIfPresent(Double.self, forKey: .ratedKW)) ?? 0
        legacyHost = try c.decodeIfPresent(String.self, forKey: .legacyHost)
        latitude = try c.decodeIfPresent(Double.self, forKey: .latitude)
        longitude = try c.decodeIfPresent(Double.self, forKey: .longitude)
    }

    public static var directory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("SunPulse", isDirectory: true)
    }

    public static var defaultURL: URL { directory.appendingPathComponent("config.json") }

    public static func load(from url: URL = defaultURL) throws -> DaemonConfig {
        try JSONDecoder().decode(DaemonConfig.self, from: Data(contentsOf: url))
    }

    public var resolvedDatabasePath: String {
        databasePath ?? Self.directory.appendingPathComponent("sunpulse.sqlite").path
    }

    /// The configuration sunpulsed runs with: the settings table over the bootstrap file
    /// (config.json now only needs `databasePath` / `apiHost`, if anything). Rating: the setting,
    /// else an estimate from the highest PV seen.
    public static func effective(bootstrap: DaemonConfig?, settings s: SiteSettings, observedMaxKW: Double?) -> DaemonConfig {
        var c = bootstrap ?? DaemonConfig(host: "")
        c.host = s.host ?? ""
        c.username = s.username
        c.certificateSHA256 = s[SiteSettings.Key.certificateSHA256]
        c.legacyHost = s[SiteSettings.Key.legacyHost]
        c.timeZone = s[SiteSettings.Key.timeZone] ?? bootstrap?.timeZone
        c.liveInterval = s.liveInterval
        c.deviceInterval = s.deviceInterval
        c.gatewayInterval = s.gatewayInterval
        c.requestTimeout = s.requestTimeout
        c.probeCap = Double(s.probeCapMinutes) * 60
        c.apiPort = s.apiPort
        c.panelLowPercent = s.panelLowPercent
        c.panelAlertMinutes = s.panelAlertMinutes
        c.ratedKW = SiteSettings.effectiveRatedKW(setting: s.ratedKW, observedMaxKW: observedMaxKW).kW
        c.latitude = s.latitude
        c.longitude = s.longitude
        c.roofAzimuthOffset = s.roofAzimuthOffset
        c.alertRules = alertRules(s)
        return c
    }

    /// Changes that need a new gateway session or listener: sunpulsed restarts itself for these.
    public func needsRestart(comparedTo o: DaemonConfig) -> Bool {
        host != o.host || username != o.username || certificateSHA256 != o.certificateSHA256 ||
            apiPort != o.apiPort || apiHost != o.apiHost || resolvedTimeZone != o.resolvedTimeZone ||
            requestTimeout != o.requestTimeout
    }

    /// Configured location, else the time zone's representative city (estimate).
    public var location: SiteLocation {
        SiteLocation.resolve(latitude: latitude, longitude: longitude, timeZone: resolvedTimeZone)
    }

    public var resolvedTimeZone: TimeZone {
        timeZone.flatMap(TimeZone.init(identifier:)) ?? .current
    }
}

public enum Secrets {
    public static let pvsAccount = "pvs"
    public static let apiAccount = "api"

    /// env `SUNPULSE_PVS_PASSWORD`, else the `pvs-password` file written by the app's Settings,
    /// else the Keychain (older setups).
    public static func pvsPassword(keychain: KeychainStore = KeychainStore(),
                                   file: TokenFile = PasswordFile.store(),
                                   env: [String: String] = ProcessInfo.processInfo.environment) -> String? {
        if let p = env["SUNPULSE_PVS_PASSWORD"], !p.isEmpty { return p }
        if let p = try? file.read(), !p.isEmpty { return p }
        return try? keychain.get(account: pvsAccount)
    }

    /// API bearer token from `api-token` in the config directory (0600). On first run it migrates
    /// the token an older sunpulsed stored in the Keychain (account `api`), or generates a new one.
    /// After that the Keychain `api` item is never read.
    public static func apiToken(file: TokenFile = TokenFile(), keychain: KeychainStore = KeychainStore()) throws -> String {
        try file.loadOrCreate(migrating: { try? keychain.get(account: apiAccount) })
    }
}
