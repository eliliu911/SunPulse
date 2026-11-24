import Foundation

/// Where the sun is computed from: the configured location, else a representative city for the
/// system time zone (an estimate, labelled "按时区估算" in the app). Never the power curve.
public struct SiteLocation: Equatable, Sendable {
    public var latitude: Double
    public var longitude: Double
    /// true = derived from the time zone, not set by the user.
    public var estimated: Bool

    public init(latitude: Double, longitude: Double, estimated: Bool) {
        self.latitude = latitude; self.longitude = longitude; self.estimated = estimated
    }

    public static func resolve(latitude: Double?, longitude: Double?, timeZone: TimeZone = .current) -> SiteLocation {
        if let latitude, let longitude { return SiteLocation(latitude: latitude, longitude: longitude, estimated: false) }
        return approximate(timeZone)
    }

    /// Representative coordinates for a time zone: a table of common zones (rounded to 0.1°), else
    /// the zone's standard meridian at 35° latitude on the hemisphere of the zone's region.
    public static func approximate(_ tz: TimeZone) -> SiteLocation {
        if let c = table[tz.identifier] { return SiteLocation(latitude: c.0, longitude: c.1, estimated: true) }
        let lon = DayPhase.approximateLongitude(tz)
        let south = ["Australia/", "Pacific/Auckland", "America/Argentina", "America/Sao_Paulo", "America/Santiago",
                     "Africa/Johannesburg"].contains { tz.identifier.hasPrefix($0) }
        return SiteLocation(latitude: south ? -35 : 35, longitude: lon, estimated: true)
    }

    static let table: [String: (Double, Double)] = [
        // North America
        "America/Los_Angeles": (37.4, -122.0), "America/Vancouver": (49.3, -123.1), "America/Phoenix": (33.4, -112.1),
        "America/Denver": (39.7, -105.0), "America/Boise": (43.6, -116.2), "America/Chicago": (41.9, -87.6),
        "America/New_York": (40.7, -74.0), "America/Detroit": (42.3, -83.0), "America/Toronto": (43.7, -79.4),
        "America/Halifax": (44.6, -63.6), "America/Anchorage": (61.2, -149.9), "Pacific/Honolulu": (21.3, -157.9),
        "America/Mexico_City": (19.4, -99.1), "America/Puerto_Rico": (18.5, -66.1),
        // South America
        "America/Sao_Paulo": (-23.6, -46.6), "America/Argentina/Buenos_Aires": (-34.6, -58.4),
        "America/Santiago": (-33.4, -70.7), "America/Bogota": (4.7, -74.1), "America/Lima": (-12.0, -77.0),
        // Europe / Africa
        "Europe/London": (51.5, -0.1), "Europe/Dublin": (53.3, -6.3), "Europe/Lisbon": (38.7, -9.1),
        "Europe/Madrid": (40.4, -3.7), "Europe/Paris": (48.9, 2.4), "Europe/Berlin": (52.5, 13.4),
        "Europe/Amsterdam": (52.4, 4.9), "Europe/Zurich": (47.4, 8.5), "Europe/Rome": (41.9, 12.5),
        "Europe/Stockholm": (59.3, 18.1), "Europe/Athens": (38.0, 23.7), "Europe/Istanbul": (41.0, 29.0),
        "Europe/Moscow": (55.8, 37.6), "Africa/Cairo": (30.0, 31.2), "Africa/Lagos": (6.5, 3.4),
        "Africa/Johannesburg": (-26.2, 28.0), "Africa/Nairobi": (-1.3, 36.8),
        // Asia / Oceania
        "Asia/Dubai": (25.2, 55.3), "Asia/Kolkata": (19.1, 72.9), "Asia/Bangkok": (13.8, 100.5),
        "Asia/Singapore": (1.3, 103.8), "Asia/Shanghai": (31.2, 121.5), "Asia/Hong_Kong": (22.3, 114.2),
        "Asia/Taipei": (25.0, 121.6), "Asia/Seoul": (37.6, 127.0), "Asia/Tokyo": (35.7, 139.7),
        "Asia/Manila": (14.6, 121.0), "Asia/Jakarta": (-6.2, 106.8), "Australia/Perth": (-31.95, 115.9),
        "Australia/Adelaide": (-34.9, 138.6), "Australia/Brisbane": (-27.5, 153.0), "Australia/Sydney": (-33.9, 151.2),
        "Australia/Melbourne": (-37.8, 145.0), "Pacific/Auckland": (-36.8, 174.8),
    ]
}
