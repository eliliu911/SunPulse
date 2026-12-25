import Foundation
import SunPulseKit
import SunPulseStore

/// GET /api/v1/history?period=day|week|month|year&start=YYYY-MM-DD — everything the History page
/// shows for one period in one call. `start` is the first local day (the app picks the week's
/// first day by its locale); `end` is exclusive.
public struct HistoryReport: Codable, Sendable, Equatable {
    public enum Period: String, Codable, Sendable { case day, week, month, year }

    public struct Comparison: Codable, Sendable, Equatable {
        /// Up to the same point in time (the current period is compared with the same elapsed span).
        public var current: EnergyTotals
        public var previous: EnergyTotals
        public var previousStart: String
    }

    public struct ExpectedDay: Codable, Sendable, Equatable {
        public var day: String
        public var kWh: Double
    }

    public var period: Period
    public var start: String
    public var end: String
    /// Sums of `rows` (days in the period, or months for a year).
    public var totals: EnergyRow
    public var daysWithData: Int
    public var partialDays: Int
    /// Self-sufficiency base: complete days only (all days when none is complete).
    public var completeTotals: EnergyTotals
    public var comparison: Comparison?
    public var peakKW: Double?
    public var peakTs: Int64?
    public var bestDay: EnergyRow?
    /// day: the day itself; week / month: each day with data; year: each month.
    public var rows: [EnergyRow]
    /// day only: 15-minute energy, 5-minute power (≤ 288 points), per-panel energy.
    public var slots: [EnergySlotRow]
    public var power: [PowerPoint]
    public var panels: [PanelEnergyRow]
    public var gaps: [EnergyGapRow]
    /// week / month: a clear-day reference per day (clear-sky model of the arrays, scaled to the
    /// best recent day). Empty without array geometry.
    public var expected: [ExpectedDay]

    public static func build(db: SunPulseDatabase, config: DaemonConfig, period: Period, start: String,
                             now: Date = Date()) throws -> HistoryReport {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = db.timeZone
        guard let b = db.dayBounds(start) else { throw HistoryError.badStart }
        let startDate = Date(timeIntervalSince1970: TimeInterval(b.0))
        let comp: (Calendar.Component, Int) = switch period {
        case .day: (.day, 1); case .week: (.day, 7); case .month: (.month, 1); case .year: (.year, 1)
        }
        let endDate = cal.date(byAdding: comp.0, value: comp.1, to: startDate)!
        let end = db.dayString(endDate)

        let days = try db.energy(.day, from: start, to: end)
        let rows = period == .year ? try db.energy(.month, from: start, to: end) : days
        var totals = EnergyRow(period: start, pvKWh: 0, importedKWh: 0, exportedKWh: 0, loadKWh: 0)
        var all = EnergyTotals(), complete = EnergyTotals()
        var partial = 0
        for d in days {
            let t = EnergyTotals(pvKWh: d.pvKWh, importedKWh: d.importedKWh, exportedKWh: d.exportedKWh)
            all = all + t
            if (d.missingMinutes ?? 0) >= 15 { partial += 1 } else { complete = complete + t }
        }
        totals.pvKWh = all.pvKWh; totals.importedKWh = all.importedKWh
        totals.exportedKWh = all.exportedKWh; totals.loadKWh = all.loadKWh
        if period == .day, let d = days.first {
            totals.dataFrom = d.dataFrom; totals.dataTo = d.dataTo
            totals.missingMinutes = d.missingMinutes; totals.gapMinutes = d.gapMinutes
        }

        // Same elapsed span of the previous period; up to the last sample, not further than there is data.
        let prevStartDate = cal.date(byAdding: comp.0, value: -comp.1, to: startDate)!
        var comparison: Comparison?
        if let recorded = try db.recorded() {
            let to = min(now, endDate, recorded.until)
            let prevEnd = min(prevStartDate.addingTimeInterval(to.timeIntervalSince(startDate)), startDate)
            if let cur = try db.comparableEnergy(from: startDate, to: to, recorded: recorded),
               let prev = try db.comparableEnergy(from: prevStartDate, to: prevEnd, recorded: recorded),
               prev.pvKWh > 0 || prev.importedKWh > 0 {
                comparison = Comparison(current: cur, previous: prev, previousStart: db.dayString(prevStartDate))
            }
        }

        let peak = try db.peakPV(fromDay: start, toDay: end)
        let best = period == .day ? nil : days.filter { $0.pvKWh > 0 }.max { $0.pvKWh < $1.pvKWh }

        var slots: [EnergySlotRow] = [], power: [PowerPoint] = [], panels: [PanelEnergyRow] = []
        if period == .day {
            slots = try db.energySlotRows(from: startDate, to: endDate)
            power = try db.powerHistory(from: startDate, to: endDate, step: 300)
            panels = try db.panelEnergy(day: start)
        }
        let gaps = try db.energyGaps(from: startDate, to: endDate)
        let expected = (period == .week || period == .month)
            ? try expectedDays(db: db, config: config, from: startDate, to: endDate, cal: cal, now: now) : []

        return HistoryReport(period: period, start: start, end: end, totals: totals,
                             daysWithData: days.filter { $0.dataFrom != nil || $0.pvKWh > 0 || $0.importedKWh > 0 }.count,
                             partialDays: partial, completeTotals: complete.pvKWh > 0 || complete.importedKWh > 0 ? complete : all,
                             comparison: comparison, peakKW: peak?.kW, peakTs: peak?.ts, bestDay: best,
                             rows: rows, slots: slots, power: power, panels: panels, gaps: gaps, expected: expected)
    }

    enum HistoryError: Error { case badStart }

    /// Clear-sky energy of the arrays per day (relative units), scaled so the best complete day of
    /// the last 60 days matches it: "what a clear day would have made".
    static func expectedDays(db: SunPulseDatabase, config: DaemonConfig, from: Date, to: Date,
                             cal: Calendar, now: Date) throws -> [ExpectedDay] {
        let arrays = try db.panelGroups().compactMap { g -> (az: Double, tilt: Double, n: Double)? in
            guard let az = g.azimuth, let tilt = g.tilt, let n = g.expectedCount, n > 0 else { return nil }
            return (az + config.roofAzimuthOffset, tilt, Double(n))
        }
        guard !arrays.isEmpty else { return [] }
        let loc = config.location
        func clearSky(_ dayStart: Date) -> Double {
            var sum = 0.0
            var t = dayStart
            let end = cal.date(byAdding: .day, value: 1, to: dayStart)!
            while t < end {
                let sun = ArrayModel.sun(at: t, latitude: loc.latitude, longitude: loc.longitude)
                if sun.elevation > 0 {
                    for a in arrays {
                        sum += a.n * ArrayModel.clearSkyPOA(elevation: sun.elevation, azimuth: sun.azimuth, tilt: a.tilt, planeAzimuth: a.az)
                    }
                }
                t = t.addingTimeInterval(900)
            }
            return sum
        }
        // Calibration: best ratio actual / clear-sky over complete days of the last 60.
        let today = cal.startOfDay(for: now)
        let calFrom = cal.date(byAdding: .day, value: -60, to: today)!
        var k = 0.0
        for d in try db.energy(.day, from: db.dayString(calFrom), to: db.dayString(today))
        where (d.missingMinutes ?? 0) < 15 && d.pvKWh > 0 {
            guard let b = db.dayBounds(d.period) else { continue }
            let c = clearSky(Date(timeIntervalSince1970: TimeInterval(b.0)))
            if c > 0 { k = max(k, d.pvKWh / c) }
        }
        guard k > 0 else { return [] }
        // Only days that can be compared: from the first day with data up to today (no future days).
        let firstDay = try db.energy(.day, from: db.dayString(from), to: db.dayString(to)).map(\.period).min()
        guard let firstDay, let firstBounds = db.dayBounds(firstDay) else { return [] }
        var out: [ExpectedDay] = []
        var d = max(from, Date(timeIntervalSince1970: TimeInterval(firstBounds.0)))
        let stop = min(to, cal.date(byAdding: .day, value: 1, to: today)!)
        while d < stop {
            out.append(ExpectedDay(day: db.dayString(d), kWh: k * clearSky(d)))
            d = cal.date(byAdding: .day, value: 1, to: d)!
        }
        return out
    }
}
