import Foundation

/// The energy of two periods up to the same point in time, for "12 % vs. yesterday". One rule for
/// the overview (today and yesterday, live or at a replayed moment) and for the History page.
public enum EnergyComparison {
    public typealias Slot = (slot: Int64, totals: EnergyTotals)
    public typealias Gap = (start: Int64, end: Int64, totals: EnergyTotals)

    /// Energy in [from, to): 15-minute slots, the one that `to` cuts by its share, and outages that lie
    /// inside. nil when too much solar energy cannot be placed: the records begin later than `from`, or
    /// an outage across either end holds more than 2 % of the rest (its energy is known only as a whole).
    /// - recordedFrom / recordedUntil: first and last sample; the last slot holds energy only up to it.
    public static func energy(from: Date, to: Date, slots: [Slot], gaps: [Gap],
                              recordedFrom: Date?, recordedUntil: Date) -> EnergyTotals? {
        let a = from.timeIntervalSince1970, b = to.timeIntervalSince1970
        guard b > a, let first = recordedFrom?.timeIntervalSince1970 else { return nil }
        if first > a + 1200, !gaps.contains(where: { Double($0.start) <= a && Double($0.end) > a }) { return nil }
        var sum = EnergyTotals(), unplaced = 0.0
        for s in slots {
            let start = Double(s.slot)
            guard start >= a, start < b else { continue }
            let last = recordedUntil.timeIntervalSince1970
            let end = last > start ? min(start + 900, last) : start + 900
            let f = min(1, (b - start) / (end - start))
            sum = sum + EnergyTotals(pvKWh: s.totals.pvKWh * f, importedKWh: s.totals.importedKWh * f, exportedKWh: s.totals.exportedKWh * f)
        }
        for g in gaps where Double(g.end) > a && Double(g.start) < b {
            if Double(g.start) >= a && Double(g.end) <= b { sum = sum + g.totals } else { unplaced += g.totals.pvKWh }
        }
        return unplaced > max(0.05, 0.02 * sum.pvKWh) ? nil : sum
    }

    /// Relative change of solar energy (0.12 = 12 % more); nil while the earlier period had made next to nothing.
    public static func change(_ current: Double, from previous: Double) -> Double? {
        previous > 0.05 ? (current - previous) / previous : nil
    }
}
