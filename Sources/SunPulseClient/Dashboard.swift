import Foundation
import SunPulseKit

// MARK: - Gauges

public enum GaugeMath {
    /// 0…1 fill for a ratio gauge.
    public static func fraction(_ value: Double?, of maximum: Double) -> Double {
        guard let value, maximum > 0, value.isFinite else { return 0 }
        return min(1, max(0, value / maximum))
    }

    /// Bidirectional gauge centred at 0.5: returns the filled span (start, end) in 0…1 for a value in
    /// −range…+range. Positive (import) grows to the right, negative (export) to the left.
    public static func centeredSpan(_ value: Double, range: Double) -> (start: Double, end: Double) {
        guard range > 0, value.isFinite else { return (0.5, 0.5) }
        let f = min(1, max(-1, value / range)) / 2
        return f >= 0 ? (0.5, 0.5 + f) : (0.5 + f, 0.5)
    }
}

public enum NetDirection: Equatable, Sendable {
    case importing, exporting, balanced
    /// Sign convention: positive = net import from the grid.
    public init(_ net: Double, tolerance: Double = 0.005) {
        self = net > tolerance ? .importing : net < -tolerance ? .exporting : .balanced
    }
}

// MARK: - Replay (timeline)

/// Values for one moment of today, rebuilt from history (live mode uses `at: now`).
public struct DaySnapshot: Equatable, Sendable {
    public var time: Date
    public var live: APILive?
    public var totals: APIEnergy
    /// Hours of today up to `time` (later hours omitted, the current one only as far as `time`).
    public var hours: [HourEnergy]
    public var peakPV: (kW: Double, at: Date)?

    public static func == (a: DaySnapshot, b: DaySnapshot) -> Bool {
        a.time == b.time && a.live == b.live && a.totals == b.totals && a.hours == b.hours
            && a.peakPV?.kW == b.peakPV?.kW && a.peakPV?.at == b.peakPV?.at
    }
}

public enum Replay {
    /// - points: today's power curve; - slots: today's 15-minute energy (nil: an older sunpulsed, energy
    ///   is estimated from `points`); - gaps: outages, counted in the totals once they are over;
    /// - live: latest live sample (used when `time` is at/after it, so live mode shows exact current values).
    public static func snapshot(at time: Date, points: [APIPowerPoint], slots: [APIEnergySlot]?, gaps: [APIEnergyGap] = [],
                                live: APILive?, day: String, now: Date = Date(), calendar: Calendar = .current) -> DaySnapshot {
        let past = points.filter { $0.date <= time }
        var current: APILive?
        if let live, live.date <= time.addingTimeInterval(1), time.timeIntervalSince(live.date) < 900 {
            current = live
        } else if let p = past.last {
            var l = APILive(ts: p.ts, pvKW: p.pvKW, gridKW: p.gridKW, loadKW: p.loadKW)
            // As live: the flows use the PV read together with grid and load, so they balance.
            l.snapshotPVKW = p.snapshotPVKW
            l.gridAgeS = p.gridAgeS
            current = l
        }
        let hrs = slots.map { Hourly.fromSlots($0.compactMap { part($0, until: time, now: now) }, calendar: calendar) }
            ?? Hourly.estimate(from: past, step: 300, calendar: calendar)
        var t = APIEnergy(period: day, pvKWh: 0, importedKWh: 0, exportedKWh: 0, loadKWh: 0)
        for h in hrs { t.pvKWh += h.pvKWh; t.importedKWh += h.importedKWh; t.exportedKWh += h.exportedKWh }
        // An outage's energy is known only as a whole; one that began yesterday is in no day's total.
        let dayStart = calendar.startOfDay(for: time)
        for g in gaps where g.start >= dayStart && g.end <= time {
            t.pvKWh += g.pvKWh; t.importedKWh += g.importedKWh; t.exportedKWh += g.exportedKWh
        }
        t.loadKWh = max(0, t.pvKWh + t.importedKWh - t.exportedKWh)
        let peak = past.max { $0.pvKW < $1.pvKW }.flatMap { $0.pvKW > 0.02 ? ($0.pvKW, $0.date) : nil }
        return DaySnapshot(time: time, live: current, totals: t, hours: hrs, peakPV: peak)
    }

    /// The energy of a 15-minute slot up to `time`: all of it once the slot is over, an even share while
    /// it runs (the slot of `now` holds energy only up to now), nil before it.
    static func part(_ s: APIEnergySlot, until time: Date, now: Date) -> APIEnergySlot? {
        let start = Date(timeIntervalSince1970: TimeInterval(s.slot))
        let end = min(start.addingTimeInterval(900), max(now, time))
        guard time > start else { return nil }
        guard time < end else { return s }
        let f = time.timeIntervalSince(start) / end.timeIntervalSince(start)
        return APIEnergySlot(slot: s.slot, pvKWh: s.pvKWh * f, importedKWh: s.importedKWh * f,
                             exportedKWh: s.exportedKWh * f, loadKWh: s.loadKWh * f)
    }

    /// Yesterday's solar energy up to the same time of day, and today's change against it (nil while
    /// yesterday had made next to nothing). nil when either day is not known well enough to compare.
    /// - slots, gaps: of both days; - recordedFrom: yesterday's first sample; - until: last sample in `slots`.
    public static func yesterday(at time: Date, slots: [APIEnergySlot], gaps: [APIEnergyGap], recordedFrom: Date?, until: Date,
                                 calendar: Calendar = .current) -> (kWh: Double, change: Double?)? {
        let start = calendar.startOfDay(for: time), t = min(time, until)
        guard t > start, let yStart = calendar.date(byAdding: .day, value: -1, to: start) else { return nil }
        func energy(_ from: Date, _ to: Date) -> Double? {
            EnergyComparison.energy(from: from, to: to, slots: slots.map { ($0.slot, EnergyTotals(pvKWh: $0.pvKWh)) },
                                    gaps: gaps.map { ($0.from, $0.to, EnergyTotals(pvKWh: $0.pvKWh)) },
                                    recordedFrom: recordedFrom, recordedUntil: until)?.pvKWh
        }
        guard let now = energy(start, t), let then = energy(yStart, min(yStart.addingTimeInterval(t.timeIntervalSince(start)), start)) else { return nil }
        return (then, EnergyComparison.change(now, from: then))
    }

    /// Each panel's energy today up to `time`, for sharing the solar total at that moment.
    /// - slots: today's 15-minute energy per serial (sunpulsed adds to it once an hour);
    /// - counters: today's energy per serial up to `now`: what the slots do not hold yet lies between
    ///   the panel's last slot and now.
    /// A slot after a silence holds the energy of the whole silence, so it is spread over it.
    public static func panelEnergy(at time: Date, slots: [String: [APIInverterSlot]], counters: [String: Double],
                                   now: Date = Date(), calendar: Calendar = .current) -> [String: Double] {
        let t = time.timeIntervalSince1970
        func share(_ kWh: Double, _ a: Double, _ b: Double) -> Double { b > a ? kWh * min(1, max(0, (t - a) / (b - a))) : t >= b ? kWh : 0 }
        var out: [String: Double] = [:]
        for (serial, counter) in counters {
            var sum = 0.0, booked = 0.0, end: Double?
            for s in (slots[serial] ?? []).sorted(by: { $0.slot < $1.slot }) {
                let a = end ?? Double(s.slot), b = Double(s.slot) + 900
                if let k = s.kWh, k > 0 { sum += share(k, a, b); booked += k }
                end = b
            }
            let from = end ?? calendar.startOfDay(for: now).timeIntervalSince1970
            out[serial] = sum + share(max(0, counter - booked), from, now.timeIntervalSince1970)
        }
        return out
    }

    /// Solar-derived sunrise/sunset from the PV curve (first/last point above 20 W), if any.
    public static func solarWindow(_ points: [APIPowerPoint], threshold: Double = 0.02) -> (rise: Date, set: Date)? {
        let on = points.filter { $0.pvKW > threshold }
        guard let first = on.first, let last = on.last, last.date > first.date else { return nil }
        return (first.date, last.date)
    }
}

// MARK: - Panels

/// Mirrors sunpulsed's panel status. `sleeping` is the normal night state (not an error).
public enum PanelStatus: String, Sendable, CaseIterable { case producing, sleeping, low, offline }

public struct PanelInfo: Identifiable, Sendable, Equatable {
    public var id: String { inverter.serial }
    public var inverter: APIInverter
    public var label: String
    /// User-defined panel group (device.roof); nil = not assigned to any group.
    public var groupID: Int64?
    public var status: PanelStatus
    /// Output relative to the array median (−0.3 = 30 % below); nil unless producing.
    public var relative: Double?
    /// Receive time of the last report.
    public var lastReport: Date { Date(timeIntervalSince1970: TimeInterval(inverter.ts)) }
    public var isReporting: Bool { status == .producing || status == .low }
}

public struct PanelSummary: Sendable, Equatable {
    public var panels: [PanelInfo]
    public var medianKW: Double?
    public var sigmaKW: Double?
    public var online: Int
    /// No panel is producing: heatmap colours by today's energy instead of power.
    public var isSleeping: Bool
    public var lowest: PanelInfo?
    public var attention: [PanelInfo] { panels.filter { $0.status == .low || $0.status == .offline } }
    public var todayKWh: Double { panels.reduce(0) { $0 + ($1.inverter.todayKWh ?? 0) } }
    public var maxTodayKWh: Double { panels.map { $0.inverter.todayKWh ?? 0 }.max() ?? 0 }

    /// Uses the status from sunpulsed when present; older daemons get a local estimate.
    /// - silentAfter: seconds without a new report before a panel counts as offline (daytime only).
    public init(inverters: [APIInverter], now: Date, lowPercent: Double = 40,
                silentAfter: TimeInterval = 1800) {
        let sorted = inverters.sorted { $0.serial < $1.serial }
        let fresh = sorted.filter { now.timeIntervalSince1970 - Double($0.ts) < silentAfter }
        let legacyMedian = PanelAnalysis.median(fresh.map(\.acKW))
        let legacyNight = (legacyMedian ?? 0) < PanelAnalysis.minMedianKW
        var list: [PanelInfo] = sorted.enumerated().map { i, inv in
            let status: PanelStatus
            if let s = inv.status.flatMap(PanelStatus.init(rawValue:)) {
                status = s
            } else {
                let stale = now.timeIntervalSince1970 - Double(inv.ts) >= silentAfter
                status = legacyNight ? .sleeping : stale ? .offline
                    : PanelAnalysis.isLow(inv.acKW, median: legacyMedian, belowPercent: lowPercent) ? .low : .producing
            }
            return PanelInfo(inverter: inv, label: PanelAnalysis.label(index: i), groupID: inv.roof.flatMap { Int64($0) },
                             status: status, relative: nil)
        }
        let reporting = list.filter(\.isReporting).map(\.inverter.acKW)
        let median = PanelAnalysis.median(reporting)
        for i in list.indices where list[i].isReporting {
            list[i].relative = PanelAnalysis.relativeToMedian(list[i].inverter.acKW, median: median)
        }
        panels = list
        medianKW = median
        sigmaKW = PanelAnalysis.standardDeviation(reporting)
        online = reporting.count
        isSleeping = reporting.isEmpty
        lowest = list.filter(\.isReporting).min { $0.inverter.acKW < $1.inverter.acKW }
    }
}

extension PanelSummary {
    /// The panels as they were at `time` today, judged by the same rules as sunpulsed's live states.
    /// - inverters: the panels now (identity and group); - curves: today's 5-minute power per serial;
    /// - energy: each panel's energy up to `time`; - power: today's site power curve;
    /// - keys: comparison key per serial (its facing), as in `PanelAnalysis.peerMedians`.
    public static func replay(at time: Date, inverters: [APIInverter], curves: [String: [APIInverterPoint]],
                              energy: [String: Double], power: [APIPowerPoint], sunElevation: Double, ratedKW: Double,
                              keys: [String: String], lowPercent: Double, silentAfter: TimeInterval) -> PanelSummary {
        let rated = ratedKW > 0 ? ratedKW : 1
        let past = power.filter { $0.date <= time }
        let sitePV = past.last.flatMap { time.timeIntervalSince($0.date) < 900 ? $0.pvKW : nil }
        let threshold = rated * PanelAnalysis.daytimeShare
        let lastDark = past.last { $0.pvKW <= threshold }?.ts ?? 0
        let daytimeSince = past.first { $0.pvKW > threshold && $0.ts > lastDark }?.date

        var rows = inverters.map { now -> APIInverter in
            let pts = curves[now.serial] ?? []
            let known = ReplayCurve.known(pts, at: time)
            var r = now
            r.ts = known?.ts ?? 0
            r.acKW = known?.kW ?? 0
            r.heatsinkC = ReplayCurve.nearestTemp(pts, at: time)
            r.todayKWh = energy[now.serial] ?? 0
            // Not recorded per moment.
            r.measuredAt = nil; r.acVolts = nil; r.acAmps = nil; r.frequencyHz = nil
            r.dcVolts = nil; r.dcAmps = nil; r.dcKW = nil; r.lifetimeKWh = nil; r.lastSeen = nil
            return r
        }
        let fresh = rows.filter { time.timeIntervalSince1970 - Double($0.ts) < silentAfter }
        let peers = PanelAnalysis.peerMedians(fresh.map { ($0.serial, keys[$0.serial], $0.acKW) })
        let judged = PanelAnalysis.lowJudgementAllowed(sunElevation: sunElevation, arrayKW: fresh.isEmpty ? sitePV : fresh.reduce(0) { $0 + $1.acKW },
                                                       ratedKW: rated)
        for i in rows.indices {
            let last = rows[i].ts > 0 ? Date(timeIntervalSince1970: TimeInterval(rows[i].ts)) : nil
            var state = PanelAnalysis.state(lastReport: last, kW: rows[i].acKW, now: time, sitePVKW: sitePV, ratedKW: rated,
                                            daytimeSince: daytimeSince, median: peers[rows[i].serial], lowPercent: lowPercent,
                                            silentAfter: silentAfter, sunUp: sunElevation > SolarClock.horizon)
            if state == .low && !judged { state = .producing }
            rows[i].status = state.rawValue
            if state == .sleeping || state == .offline { rows[i].acKW = 0 }
        }
        return PanelSummary(inverters: rows, now: time, lowPercent: lowPercent, silentAfter: silentAfter)
    }
}
