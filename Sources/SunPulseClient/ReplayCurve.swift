import Foundation

/// Pure maths behind the roof replay: one panel's power curve (from /inverters/{serial}/history)
/// read at an instant. Points more than 15 minutes apart are a gap: no data, never a guess.
public enum ReplayCurve {
    /// Power (kW) at `t`, linear between neighbouring points; 0 in a gap or after the last point.
    public static func interpolate(_ pts: [APIInverterPoint], at t: Date) -> Double {
        let ts = Int64(t.timeIntervalSince1970)
        guard let i = pts.firstIndex(where: { $0.ts >= ts }) else { return 0 } // after the last point: nothing recorded
        if i == 0 { return pts[0].ts - ts < 600 ? pts[0].kW : 0 }
        let a = pts[i - 1], b = pts[i]
        guard b.ts - a.ts <= 900 else { return 0 } // a gap: no data, not a guess
        let k = Double(ts - a.ts) / Double(max(1, b.ts - a.ts))
        return a.kW + (b.kW - a.kW) * k
    }

    /// The last report at or before `t`: its time, and the power at `t` (linear to the next report;
    /// held over a longer silence, as the live view holds it). nil before the first report.
    public static func known(_ pts: [APIInverterPoint], at t: Date) -> (ts: Int64, kW: Double)? {
        let ts = Int64(t.timeIntervalSince1970)
        guard let i = pts.lastIndex(where: { $0.ts <= ts }) else { return nil }
        let a = pts[i]
        guard i + 1 < pts.count, pts[i + 1].ts - a.ts <= 900 else { return (a.ts, a.kW) }
        let b = pts[i + 1]
        return (a.ts, a.kW + (b.kW - a.kW) * Double(ts - a.ts) / Double(max(1, b.ts - a.ts)))
    }

    /// The temperature recorded nearest to `t` (within 15 minutes; otherwise no data).
    public static func nearestTemp(_ pts: [APIInverterPoint], at t: Date) -> Double? {
        let ts = Int64(t.timeIntervalSince1970)
        return pts.lazy.filter { $0.heatsinkC != nil && abs($0.ts - ts) <= 900 }
            .min { abs($0.ts - ts) < abs($1.ts - ts) }?.heatsinkC
    }

    /// Energy (kWh) from the first point up to `t` (trapezoids; gaps contribute nothing).
    public static func integrate(_ pts: [APIInverterPoint], until t: Date) -> Double {
        let ts = Int64(t.timeIntervalSince1970)
        var e = 0.0
        for i in 1..<max(1, pts.count) where pts[i - 1].ts < ts {
            let a = pts[i - 1], b = pts[i]
            guard b.ts - a.ts <= 900 else { continue }
            let end = min(b.ts, ts)
            let kb = a.kW + (b.kW - a.kW) * Double(end - a.ts) / Double(max(1, b.ts - a.ts))
            e += (a.kW + kb) / 2 * Double(end - a.ts) / 3600
        }
        return e
    }
}
