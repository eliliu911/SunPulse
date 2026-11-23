import Foundation

/// Energy for one clock hour (for charts and sparklines).
public struct HourEnergy: Sendable, Equatable, Identifiable {
    public var id: Date { hour }
    public var hour: Date
    public var pvKWh: Double
    public var importedKWh: Double
    public var exportedKWh: Double
    public var loadKWh: Double { max(0, pvKWh + importedKWh - exportedKWh) }

    public init(hour: Date, pvKWh: Double = 0, importedKWh: Double = 0, exportedKWh: Double = 0) {
        self.hour = hour; self.pvKWh = pvKWh; self.importedKWh = importedKWh; self.exportedKWh = exportedKWh
    }
}

public enum Hourly {
    static func hourStart(_ d: Date, _ cal: Calendar) -> Date {
        cal.dateInterval(of: .hour, for: d)?.start ?? d
    }

    /// Sums 15-minute counter slots into hours (the accurate source).
    public static func fromSlots(_ slots: [APIEnergySlot], calendar: Calendar = .current) -> [HourEnergy] {
        var out: [Date: HourEnergy] = [:]
        for s in slots {
            let h = hourStart(Date(timeIntervalSince1970: TimeInterval(s.slot)), calendar)
            var e = out[h] ?? HourEnergy(hour: h)
            e.pvKWh += s.pvKWh; e.importedKWh += s.importedKWh; e.exportedKWh += s.exportedKWh
            out[h] = e
        }
        return out.values.sorted { $0.hour < $1.hour }
    }

    /// Estimate from averaged power points when slots are unavailable (older sunpulsed):
    /// each point covers `step` seconds. Display only; stored energy always comes from counters.
    public static func estimate(from points: [APIPowerPoint], step: Int, calendar: Calendar = .current) -> [HourEnergy] {
        let hours = Double(step) / 3600
        var out: [Date: HourEnergy] = [:]
        for p in points {
            let h = hourStart(p.date, calendar)
            var e = out[h] ?? HourEnergy(hour: h)
            e.pvKWh += max(0, p.pvKW) * hours
            if let g = p.gridKW {
                if g > 0 { e.importedKWh += g * hours } else { e.exportedKWh += -g * hours }
            }
            out[h] = e
        }
        return out.values.sorted { $0.hour < $1.hour }
    }

    /// Running totals for sparklines.
    public static func cumulative(_ hours: [HourEnergy], _ value: (HourEnergy) -> Double) -> [Double] {
        var sum = 0.0
        return hours.map { sum += value($0); return sum }
    }
}
