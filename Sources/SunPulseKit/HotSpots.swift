import Foundation

/// Thermal hot spots: a panel's heat-sink temperature against the median of the panels facing the
/// same way at the same moment (panels in the sun run hotter than ones facing away, so comparing
/// across orientations flags orientation, not faults). A facing with fewer than `minPeers` readings
/// is not judged: correcting a whole-roof median for irradiance would need a tilt/irradiance model
/// that is itself a guess, and a wrong guess raises false alarms.
public enum HotSpots {
    public struct Result: Equatable, Sendable {
        /// serial → °C above its facing's median.
        public var hot: [String: Double] = [:]
        /// Facings with readings but too few to compare.
        public var unjudged: [PanelOrientation.Facing] = []
    }

    public static func find(temps: [String: Double], facing: [String: PanelOrientation.Facing],
                            delta: Double, minPeers: Int = 3) -> Result {
        var groups: [PanelOrientation.Facing: [(String, Double)]] = [:]
        for (s, c) in temps { if let f = facing[s] { groups[f, default: []].append((s, c)) } }
        var r = Result()
        for f in PanelOrientation.Facing.allCases {
            guard let g = groups[f], !g.isEmpty else { continue }
            guard g.count >= minPeers, let med = PanelAnalysis.median(g.map(\.1)) else { r.unjudged.append(f); continue }
            for (s, c) in g where c - med >= delta { r.hot[s] = c - med }
        }
        return r
    }
}
