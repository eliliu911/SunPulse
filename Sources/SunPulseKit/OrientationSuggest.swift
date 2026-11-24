import Foundation

/// Suggests orientation groups from the timing of each panel's daily curve (never applied by
/// itself: the user confirms or renames on the Panels page).
public enum OrientationSuggest {
    public enum Cluster: String, Sendable, Codable, CaseIterable {
        /// 上午较强（偏东）
        case morning
        /// 正午
        case noon
        /// 下午较强（偏西）
        case afternoon
    }

    public enum Confidence: String, Sendable, Codable { case high, medium, low }

    /// One panel on one clear day: energy before / after solar noon (kWh) and the minute of peak
    /// power relative to solar noon (negative = before).
    public struct PanelDay: Sendable, Equatable, Codable {
        public var serial: String
        public var amKWh: Double
        public var pmKWh: Double
        public var peakMinutesFromNoon: Double?
        public init(serial: String, amKWh: Double, pmKWh: Double, peakMinutesFromNoon: Double? = nil) {
            self.serial = serial; self.amKWh = amKWh; self.pmKWh = pmKWh; self.peakMinutesFromNoon = peakMinutesFromNoon
        }
        /// (AM − PM) / (AM + PM): +1 all morning, −1 all afternoon.
        public var balance: Double? {
            let t = amKWh + pmKWh
            return t > 0.01 ? (amKWh - pmKWh) / t : nil
        }
    }

    public struct Suggestion: Sendable, Equatable, Codable {
        public var cluster: Cluster
        public var serials: [String]
        public var confidence: Confidence
        /// Mean AM/PM balance of the cluster.
        public var balance: Double
    }

    /// Balance beyond ±`split` = clearly morning / afternoon.
    public static let split = 0.15

    public static func cluster(_ balance: Double) -> Cluster {
        balance > split ? .morning : balance < -split ? .afternoon : .noon
    }

    /// Needs every panel's day to be usable; returns clusters with members, largest first.
    public static func suggest(_ days: [PanelDay]) -> [Suggestion] {
        let usable = days.compactMap { d in d.balance.map { (d.serial, $0) } }
        guard usable.count >= 2 else { return [] }
        var groups: [Cluster: [(String, Double)]] = [:]
        for (s, b) in usable { groups[cluster(b), default: []].append((s, b)) }
        return groups.map { c, members in
            let bs = members.map(\.1)
            let mean = bs.reduce(0, +) / Double(bs.count)
            // Confidence: how far the members sit from the cluster boundaries (0.15).
            let margin = bs.map { b -> Double in
                switch c {
                case .morning: b - split
                case .afternoon: -split - b
                case .noon: split - abs(b)
                }
            }.min() ?? 0
            let conf: Confidence = margin >= 0.1 ? .high : margin >= 0.04 ? .medium : .low
            return Suggestion(cluster: c, serials: members.map(\.0).sorted(), confidence: conf, balance: mean)
        }
        .sorted { $0.serials.count != $1.serials.count ? $0.serials.count > $1.serials.count : $0.cluster.rawValue < $1.cluster.rawValue }
    }
}
