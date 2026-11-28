import Foundation
import SunPulseKit

/// One panel over one 15-minute slot (`/history/inverters/slots`, sunpulsed ≥ 0.11.22).
public struct APIInverterSlot: Codable, Sendable, Equatable {
    public var slot: Int64
    public var serial: String
    public var kwAvg: Double
    public var kwMax: Double
    public var kWh: Double?
    public var heatsinkAvg: Double?
    public var heatsinkMax: Double?
    public var samples: Int
    public init(slot: Int64, serial: String, kwAvg: Double, kwMax: Double = 0, kWh: Double? = nil,
                heatsinkAvg: Double? = nil, heatsinkMax: Double? = nil, samples: Int = 3) {
        self.slot = slot; self.serial = serial; self.kwAvg = kwAvg; self.kwMax = kwMax; self.kWh = kWh
        self.heatsinkAvg = heatsinkAvg; self.heatsinkMax = heatsinkMax; self.samples = samples
    }
    public var date: Date { Date(timeIntervalSince1970: TimeInterval(slot)) }
}

/// Multi-day comparison of one panel: each local day's 15-minute curve on a shared clock axis,
/// either in watts or as a ratio to the median of its peers (same facing) in the same slot.
public enum PanelOverlay {
    public enum Mode: String, Sendable, CaseIterable { case watts, ratio }

    public struct Point: Sendable, Equatable {
        /// Local day ("yyyy-MM-dd") and hours since its local midnight at the slot's middle.
        public var day: String
        public var hour: Double
        public var value: Double
        /// Runs of consecutive slots; a missing slot starts a new segment (drawn as a gap).
        public var segment: Int
    }

    public struct DayStats: Sendable, Equatable {
        public var day: String
        public var kWh: Double?
        /// Median daily energy of the peers that have that day.
        public var peerKWh: Double?
        /// Rounded to whole percent (+ 0 turns −0 into 0), so a hair below the peers reads "0 %", not "−0 %".
        public var relative: Double? {
            kWh.flatMap { k in peerKWh.flatMap { $0 > 0 ? ((k / $0 - 1) * 100).rounded() / 100 + 0 : nil } }
        }
    }

    public struct Result: Sendable, Equatable {
        public var points: [Point]
        public var days: [DayStats] // oldest first, only days with any slot of the panel
    }

    /// Peers needed in a slot (or a day) before the panel is compared against them.
    public static let minPeers = 2
    /// Ratio only where the peers make at least this share of their best slot that day.
    public static let minDayShare = 0.25
    static let step: Int64 = 900

    public static func build(slots: [APIInverterSlot], serial: String, peers: Set<String>, mode: Mode,
                             timeZone: TimeZone = LocalDay.timeZone) -> Result {
        let cal = LocalDay.calendar(timeZone)
        let peers = peers.subtracting([serial])
        var peerKW: [Int64: [Double]] = [:]
        var dayKWh: [String: [String: Double]] = [:] // day → serial → kWh
        let fmt = DateFormatter()
        fmt.calendar = cal; fmt.timeZone = timeZone; fmt.locale = Locale(identifier: "en_US_POSIX"); fmt.dateFormat = "yyyy-MM-dd"
        var dayOf: [Int64: String] = [:]
        func day(_ slot: Int64) -> String {
            if let d = dayOf[slot] { return d }
            let d = fmt.string(from: Date(timeIntervalSince1970: TimeInterval(slot)))
            dayOf[slot] = d
            return d
        }
        for s in slots where s.serial == serial || peers.contains(s.serial) {
            if s.serial != serial { peerKW[s.slot, default: []].append(s.kwAvg) }
            if let k = s.kWh { dayKWh[day(s.slot), default: [:]][s.serial, default: 0] += k }
        }
        // Peer median per slot, and each day's highest one: at dawn and dusk a few watts against a
        // few watts swing the ratio wildly, so slots below `minDayShare` of the day's peak are skipped.
        var peerMedian: [Int64: Double] = [:], dayPeak: [String: Double] = [:]
        for (slot, ps) in peerKW where ps.count >= minPeers {
            guard let m = PanelAnalysis.median(ps) else { continue }
            peerMedian[slot] = m
            dayPeak[day(slot)] = max(dayPeak[day(slot)] ?? 0, m)
        }
        let own = slots.filter { $0.serial == serial }.sorted { $0.slot < $1.slot }
        var points: [Point] = []
        var segment = 0, last: Int64?
        for s in own {
            let value: Double?
            switch mode {
            case .watts: value = s.kwAvg * 1000
            case .ratio:
                if let m = peerMedian[s.slot],
                   m >= max(PanelAnalysis.minMedianKW, minDayShare * (dayPeak[day(s.slot)] ?? 0)) {
                    value = s.kwAvg / m
                } else { value = nil }
            }
            let d = day(s.slot)
            guard let value else { last = nil; continue }
            let continues = last.map { s.slot - $0 == step } ?? false
            if !continues || points.last?.day != d { segment += 1 }
            last = s.slot
            let mid = Date(timeIntervalSince1970: TimeInterval(s.slot + step / 2))
            let midnight = cal.startOfDay(for: Date(timeIntervalSince1970: TimeInterval(s.slot)))
            // Clock hours (wall time), so a DST day still lines up with the others.
            let c = cal.dateComponents([.hour, .minute, .second], from: mid)
            var hour = Double(c.hour ?? 0) + Double(c.minute ?? 0) / 60 + Double(c.second ?? 0) / 3600
            if cal.startOfDay(for: mid) > midnight { hour += 24 } // last slot's middle past midnight
            points.append(Point(day: d, hour: hour, value: value, segment: segment))
        }
        let ownDays = Set(own.map { day($0.slot) })
        let days = ownDays.sorted().map { d -> DayStats in
            let bySerial = dayKWh[d] ?? [:]
            let peerVals = bySerial.filter { $0.key != serial }.map(\.value)
            return DayStats(day: d, kWh: bySerial[serial],
                            peerKWh: peerVals.count >= minPeers ? PanelAnalysis.median(peerVals) : nil)
        }
        return Result(points: points, days: days)
    }
}
