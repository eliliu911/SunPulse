import Foundation

/// Site power for one moment, combining livedata and the built-in meters.
/// Signs: `gridKW` > 0 = importing, < 0 = exporting.
public struct SitePower: Sendable, Equatable, Codable {
    public enum Source: String, Sendable, Codable { case livedata, meter }

    /// Local receive time. The gateway clock can be hours off, so device timestamps are not used.
    public var time: Date
    public var pvKW: Double
    public var gridKW: Double?
    public var loadKW: Double?
    public var pvSource: Source
    public var gridSource: Source?
    /// When grid comes from the meters (refreshed every ~5 min): the production meter's PV in the
    /// same snapshot, so grid, PV and load form one consistent picture (load = this + grid).
    public var snapshotPVKW: Double?
    /// Meter measurement time in the gateway's clock (compare with the live sample's device time).
    public var gridMeasuredAt: Date?

    public init(time: Date, pvKW: Double, gridKW: Double?, loadKW: Double?,
                pvSource: Source, gridSource: Source?, snapshotPVKW: Double? = nil, gridMeasuredAt: Date? = nil) {
        self.time = time; self.pvKW = pvKW; self.gridKW = gridKW; self.loadKW = loadKW
        self.pvSource = pvSource; self.gridSource = gridSource
        self.snapshotPVKW = snapshotPVKW; self.gridMeasuredAt = gridMeasuredAt
    }
}

/// Lifetime counters at one moment, used for energy by differences (never by integrating power).
public struct EnergyCounters: Sendable, Equatable, Codable {
    public var time: Date
    public var pvKWh: Double?
    public var importedKWh: Double?
    public var exportedKWh: Double?
    /// When this import / export reading was first received (nil: at `time`). The meters answer less
    /// often than the live poll, so the same reading is carried by many samples.
    public var gridTime: Date?

    public init(time: Date, pvKWh: Double? = nil, importedKWh: Double? = nil, exportedKWh: Double? = nil, gridTime: Date? = nil) {
        self.time = time; self.pvKWh = pvKWh; self.importedKWh = importedKWh; self.exportedKWh = exportedKWh
        self.gridTime = gridTime
    }

    /// These counters read after `last`: one that is missing now keeps its last known value (so the
    /// energy since then is booked when it is read again), and a grid reading that did not change
    /// keeps the time it was first received.
    public func continuing(_ last: EnergyCounters?) -> EnergyCounters {
        guard let last else { return self }
        var c = self
        c.pvKWh = pvKWh ?? last.pvKWh
        c.importedKWh = importedKWh ?? last.importedKWh
        c.exportedKWh = exportedKWh ?? last.exportedKWh
        let unchanged = c.importedKWh == last.importedKWh && c.exportedKWh == last.exportedKWh
        c.gridTime = unchanged ? last.gridTime ?? last.time : time
        return c
    }
}

/// Energy over an interval.
public struct EnergyTotals: Sendable, Equatable, Codable {
    public var pvKWh: Double = 0
    public var importedKWh: Double = 0
    public var exportedKWh: Double = 0
    /// Household consumption = pv + imported − exported (never negative).
    public var loadKWh: Double { max(0, pvKWh + importedKWh - exportedKWh) }

    public init(pvKWh: Double = 0, importedKWh: Double = 0, exportedKWh: Double = 0) {
        self.pvKWh = pvKWh; self.importedKWh = importedKWh; self.exportedKWh = exportedKWh
    }

    public static func + (a: EnergyTotals, b: EnergyTotals) -> EnergyTotals {
        EnergyTotals(pvKWh: a.pvKWh + b.pvKWh, importedKWh: a.importedKWh + b.importedKWh,
                     exportedKWh: a.exportedKWh + b.exportedKWh)
    }
}

public enum Derivation {
    /// Prefers finite livedata values; otherwise uses the production meter for PV and the
    /// consumption meter (installed at the grid, bidirectional) for grid net. Load = pv + grid.
    public static func power(live: LiveData?, meters: [MeterReading], at time: Date = Date()) -> SitePower? {
        let production = meters.first { $0.kind == .production }
        let consumption = meters.first { $0.kind == .consumption }

        let pv: Double
        let pvSource: SitePower.Source
        if let v = live?.pvKW, v.isFinite { pv = v; pvSource = .livedata }
        else if let m = production, m.totalKW.isFinite { pv = m.totalKW; pvSource = .meter }
        else { return nil }
        let pvClamped = max(0, pv) // night-time production meters read a few watts either way

        var grid: Double?
        var gridSource: SitePower.Source?
        if let v = live?.netKW, v.isFinite { grid = v; gridSource = .livedata }
        else if let m = consumption, m.totalKW.isFinite { grid = m.totalKW; gridSource = .meter }

        // livedata site_load_p when the gateway has it. Otherwise load is only knowable from one
        // consistent snapshot: production + net from the same meter reading — never live PV plus
        // a net value up to 5 minutes old (that invents a load, e.g. 0 kW while PV drops).
        var load: Double?
        var snapshotPV: Double?
        var measuredAt: Date?
        if let v = live?.loadKW, v.isFinite { load = v }
        else if gridSource == .meter, let c = consumption {
            measuredAt = c.measuredAt
            if let p = production, p.totalKW.isFinite, p.measuredAt == c.measuredAt {
                snapshotPV = max(0, p.totalKW)
                load = max(0, snapshotPV! + c.totalKW)
            } else if pvSource == .meter {
                load = grid.map { max(0, pvClamped + $0) }
            }
        } else { load = grid.map { max(0, pvClamped + $0) } }

        return SitePower(time: time, pvKW: pvClamped, gridKW: grid, loadKW: load,
                         pvSource: pvSource, gridSource: gridSource, snapshotPVKW: snapshotPV, gridMeasuredAt: measuredAt)
    }

    /// PV lifetime from livedata `pv_en`, else the production meter's `netLtea3phsumKwh`;
    /// grid import/export from the consumption meter's `posLtea` / `negLtea`.
    public static func counters(live: LiveData?, meters: [MeterReading], at time: Date = Date()) -> EnergyCounters {
        let production = meters.first { $0.kind == .production }
        let consumption = meters.first { $0.kind == .consumption }
        let pv = live?.pvLifetimeKWh.flatMap { $0.isFinite ? $0 : nil } ?? production?.netKWh
        return EnergyCounters(time: time, pvKWh: pv,
                              importedKWh: consumption?.importedKWh, exportedKWh: consumption?.exportedKWh)
    }

    /// Decreases smaller than this are treated as float noise (delta 0); larger ones as a counter reset.
    public static let resetTolerance = 1.0

    /// Increase of a lifetime counter. On a reset (counter went down by more than the tolerance)
    /// the new value is taken as the energy since the reset.
    public static func delta(from old: Double?, to new: Double?) -> Double {
        guard let old, let new, old.isFinite, new.isFinite else { return 0 }
        let d = new - old
        if d >= 0 { return d }
        if -d < resetTolerance { return 0 }
        return max(0, new)
    }

    public static func delta(from a: EnergyCounters, to b: EnergyCounters) -> EnergyTotals {
        EnergyTotals(pvKWh: delta(from: a.pvKWh, to: b.pvKWh),
                     importedKWh: delta(from: a.importedKWh, to: b.importedKWh),
                     exportedKWh: delta(from: a.exportedKWh, to: b.exportedKWh))
    }

    /// Sums consecutive counter differences into buckets keyed by the bucket start of the later sample.
    public static func buckets(_ samples: [EnergyCounters], bucketStart: (Date) -> Date) -> [Date: EnergyTotals] {
        let sorted = samples.sorted { $0.time < $1.time }
        var out: [Date: EnergyTotals] = [:]
        for (a, b) in zip(sorted, sorted.dropFirst()) {
            out[bucketStart(b.time), default: EnergyTotals()] = out[bucketStart(b.time), default: EnergyTotals()] + delta(from: a, to: b)
        }
        return out
    }

    /// Start of the 15-minute slot (UTC-aligned, which is also local-aligned for whole-quarter-hour zones).
    public static func quarterHourStart(_ d: Date) -> Date {
        Date(timeIntervalSince1970: (d.timeIntervalSince1970 / 900).rounded(.down) * 900)
    }

    /// Start of the local calendar day / month / year in `timeZone`.
    public static func periodStart(_ d: Date, _ component: Calendar.Component, timeZone: TimeZone) -> Date {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        return cal.dateInterval(of: component, for: d)?.start ?? d
    }
}
