import Foundation

/// Offline city list for the location picker (bundled `cities.txt`, no network geocoding):
/// English and Chinese name, country code, coordinates and IANA time zone.
public struct City: Sendable, Equatable, Hashable, Identifiable {
    public var nameEN: String
    public var nameZH: String
    public var country: String
    public var latitude: Double
    public var longitude: Double
    public var timeZone: String
    public var id: String { "\(nameEN)|\(country)" }

    public init(nameEN: String, nameZH: String, country: String, latitude: Double, longitude: Double, timeZone: String) {
        self.nameEN = nameEN; self.nameZH = nameZH; self.country = country
        self.latitude = latitude; self.longitude = longitude; self.timeZone = timeZone
    }
}

public enum CityCatalog {
    public static let all: [City] = {
        guard let url = Bundle.module.url(forResource: "cities", withExtension: "txt"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        return parse(text)
    }()

    /// Format: `#tz <IANA> <CC>` sets zone and country for the lines below;
    /// `en|zh|lat|lon[|tz override]` is one city; other `#` lines are comments.
    public static func parse(_ text: String) -> [City] {
        var tz = "", cc = ""
        var out: [City] = []
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            if line.hasPrefix("#tz ") {
                let f = line.split(separator: " ")
                if f.count >= 3 { tz = String(f[1]); cc = String(f[2]) }
                continue
            }
            if line.hasPrefix("#") { continue }
            let f = line.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
            guard f.count >= 4, let lat = Double(f[2]), let lon = Double(f[3]), !tz.isEmpty else { continue }
            let zone = f.count >= 5 && !f[4].isEmpty ? f[4] : tz
            out.append(City(nameEN: f[0], nameZH: f[1], country: cc, latitude: lat, longitude: lon, timeZone: zone))
        }
        return out
    }

    /// Prefix matches first, then substring matches; case and diacritics ignored. Empty query → [].
    public static func search(_ query: String, in cities: [City] = all, limit: Int = 30) -> [City] {
        let q = fold(query.trimmingCharacters(in: .whitespaces))
        guard !q.isEmpty else { return [] }
        var prefix: [City] = [], inner: [City] = []
        for c in cities {
            let en = fold(c.nameEN), zh = c.nameZH
            if en.hasPrefix(q) || zh.hasPrefix(q) { prefix.append(c) }
            else if en.contains(q) || zh.contains(q) || fold(c.timeZone).contains(q) { inner.append(c) }
        }
        return Array((prefix + inner).prefix(limit))
    }

    /// The closest city to a point (for showing a name next to coordinates), within `maxKm`.
    public static func nearest(latitude: Double, longitude: Double, in cities: [City] = all, maxKm: Double = 30) -> City? {
        var best: (City, Double)?
        for c in cities {
            let d = distanceKm(latitude, longitude, c.latitude, c.longitude)
            if d <= maxKm, best == nil || d < best!.1 { best = (c, d) }
        }
        return best?.0
    }

    public static func distanceKm(_ lat1: Double, _ lon1: Double, _ lat2: Double, _ lon2: Double) -> Double {
        let r = Double.pi / 180
        let a = sin((lat2 - lat1) * r / 2), b = sin((lon2 - lon1) * r / 2)
        let h = a * a + cos(lat1 * r) * cos(lat2 * r) * b * b
        return 2 * 6371 * asin(min(1, h.squareRoot()))
    }

    static func fold(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
    }
}
