import Foundation

/// Clear-sky plane-of-array model and the panel → array assignment solver.
///
/// The gateway reports panels by serial only; installation drawings give the arrays (orientation,
/// tilt, panel count) but not which serial sits where. Each panel's measured power curve on a clear
/// day is compared with the expected clear-sky curve of every array, and the panels are assigned
/// under the arrays' panel counts (Hungarian method). Only ever a suggestion for the user.
public enum ArrayModel {
    // MARK: Sun

    /// Solar elevation and azimuth (degrees; azimuth clockwise from north) — same ephemeris as
    /// `SunPosition`, accurate to about half a degree.
    public static func sun(at date: Date, latitude: Double, longitude: Double) -> (elevation: Double, azimuth: Double) {
        let rad = Double.pi / 180
        let n = date.timeIntervalSince1970 / 86_400 + 2_440_587.5 - 2_451_545.0
        let L = (280.460 + 0.9856474 * n).truncatingRemainder(dividingBy: 360)
        let g = (357.528 + 0.9856003 * n).truncatingRemainder(dividingBy: 360) * rad
        let lambda = (L + 1.915 * sin(g) + 0.020 * sin(2 * g)) * rad
        let eps = (23.439 - 0.0000004 * n) * rad
        let dec = asin(sin(eps) * sin(lambda))
        let ra = atan2(cos(eps) * sin(lambda), cos(lambda))
        let gmst = (280.46061837 + 360.98564736629 * n).truncatingRemainder(dividingBy: 360) * rad
        let h = gmst + longitude * rad - ra
        let phi = latitude * rad
        let el = asin(sin(phi) * sin(dec) + cos(phi) * cos(dec) * cos(h))
        // Azimuth from north, clockwise.
        let az = atan2(-sin(h), cos(phi) * tan(dec) - sin(phi) * cos(h))
        var azDeg = az / rad
        if azDeg < 0 { azDeg += 360 }
        return (el / rad, azDeg)
    }

    /// Clear-sky irradiance on a plane (W/m²): beam (Meinel air-mass model) on the tilted surface,
    /// isotropic sky diffuse and a little ground reflection. Zero with the sun below the horizon.
    public static func clearSkyPOA(elevation: Double, azimuth: Double, tilt: Double, planeAzimuth: Double) -> Double {
        guard elevation > 0 else { return 0 }
        let rad = Double.pi / 180
        let zen = (90 - elevation) * rad
        // Kasten–Young air mass.
        let am = 1 / (cos(zen) + 0.50572 * pow(96.07995 - (90 - elevation), -1.6364))
        let dni = 1353 * pow(0.7, pow(am, 0.678))
        let dhi = 0.1 * dni
        let ghi = dni * cos(zen) + dhi
        let b = tilt * rad
        let cosInc = cos(zen) * cos(b) + sin(zen) * sin(b) * cos((azimuth - planeAzimuth) * rad)
        let beam = dni * max(0, cosInc)
        let sky = dhi * (1 + cos(b)) / 2
        let ground = ghi * 0.2 * (1 - cos(b)) / 2
        return beam + sky + ground
    }

    // MARK: Assignment

    /// One array from the drawings. `alternateAzimuth`: the array may face this way instead (the
    /// solver tries both and reports the better fit).
    public struct Array: Sendable, Equatable, Codable {
        public var id: Int64
        public var name: String
        public var azimuth: Double
        public var alternateAzimuth: Double?
        public var tilt: Double
        public var count: Int
        public init(id: Int64, name: String, azimuth: Double, alternateAzimuth: Double? = nil, tilt: Double, count: Int) {
            self.id = id; self.name = name; self.azimuth = azimuth; self.alternateAzimuth = alternateAzimuth
            self.tilt = tilt; self.count = count
        }
    }

    public enum Confidence: String, Sendable, Codable { case high, medium, low }

    public struct PanelResult: Sendable, Equatable, Codable {
        public var serial: String
        public var arrayID: Int64?
        public var confidence: Confidence
        /// Normalised squared error of the fit to the assigned array (0 = perfect).
        public var cost: Double
        /// Best array by the panel's own curve, ignoring the counts.
        public var bestAlone: Int64?
    }

    public struct ArrayResult: Sendable, Equatable, Codable {
        public var id: Int64
        /// Azimuth the data supports (the drawing's, or the alternate).
        public var azimuth: Double
        /// true when the alternate azimuth fits better than the drawing.
        public var usedAlternate: Bool
        /// Total cost with the drawing's azimuth / with the alternate (nil without one).
        public var costPrimary: Double?
        public var costAlternate: Double?
    }

    public struct Result: Sendable, Equatable, Codable {
        public var panels: [PanelResult]
        public var arrays: [ArrayResult]
        /// Correlation of the whole array's measured curve with the model (≥ 0.97 = clear day).
        public var clearness: Double
        public var totalCost: Double
    }

    /// Correlation needed between measured and modelled array power for a "clear day".
    public static let clearThreshold = 0.97

    /// - samples: per serial, (time, kW) on one day.
    /// - times: the sample times to compare (sun above `minElevation`).
    public static func assign(samples: [String: [Date: Double]], times: [Date], arrays: [Array],
                              latitude: Double, longitude: Double, minElevation: Double = 3) -> Result? {
        let serials = samples.keys.sorted()
        // Skip glitch reports: every panel at 0 kW with the sun well up (seen on the PVS6).
        let ts = times.filter { t in
            let e = sun(at: t, latitude: latitude, longitude: longitude).elevation
            guard e > minElevation else { return false }
            let total = serials.reduce(0.0) { $0 + (samples[$1]?[t] ?? 0) }
            return !(e > 10 && total <= 0.001)
        }.sorted()
        guard ts.count >= 12, !serials.isEmpty, !arrays.isEmpty else { return nil }
        let suns = ts.map { sun(at: $0, latitude: latitude, longitude: longitude) }
        func curve(az: Double, tilt: Double) -> [Double] {
            suns.map { clearSkyPOA(elevation: $0.elevation, azimuth: $0.azimuth, tilt: tilt, planeAzimuth: az) }
        }
        let measured: [[Double]] = serials.map { s in ts.map { samples[s]?[$0] ?? .nan } }

        // Every combination of alternate azimuths (few arrays have one).
        let alts = arrays.indices.filter { arrays[$0].alternateAzimuth != nil }
        var best: (cost: Double, choice: Set<Int>, assign: [Int?], costs: [[Double]], clear: Double)?
        var comboCost: [Set<Int>: Double] = [:]
        for mask in 0..<(1 << alts.count) {
            let choice = Set(alts.enumerated().filter { mask & (1 << $0.offset) != 0 }.map(\.element))
            let curves = arrays.indices.map { i in
                curve(az: choice.contains(i) ? arrays[i].alternateAzimuth! : arrays[i].azimuth, tilt: arrays[i].tilt)
            }
            guard let fit = fitAndAssign(measured: measured, curves: curves, counts: arrays.map(\.count)) else { continue }
            comboCost[choice] = fit.total
            if best == nil || fit.total < best!.cost {
                best = (fit.total, choice, fit.assign, fit.costs, fit.clear)
            }
        }
        guard let best else { return nil }

        var panels: [PanelResult] = []
        for (r, s) in serials.enumerated() {
            let a = best.assign[r]
            let row = best.costs[r]
            let alone = row.indices.min { row[$0] < row[$1] }
            var conf = Confidence.low
            if let a {
                let az = azimuthOf(a, arrays, best.choice)
                // Closest competitor facing another way (same-azimuth arrays are indistinguishable).
                let other = row.indices.filter { abs(azimuthOf($0, arrays, best.choice) - az) > 1 }.map { row[$0] }.min()
                let ratio = other.map { $0 / max(row[a], 1e-6) } ?? 10
                let agrees = alone.map { abs(azimuthOf($0, arrays, best.choice) - az) <= 1 } ?? false
                conf = agrees && ratio >= 2 ? .high : agrees && ratio >= 1.3 ? .medium : .low
            }
            panels.append(PanelResult(serial: s, arrayID: a.map { arrays[$0].id }, confidence: conf,
                                      cost: a.map { row[$0] } ?? -1, bestAlone: alone.map { arrays[$0].id }))
        }
        let arrayResults = arrays.indices.map { i -> ArrayResult in
            let alt = arrays[i].alternateAzimuth != nil
            let withPrimary = comboCost.filter { !$0.key.contains(i) }.values.min()
            let withAlt = alt ? comboCost.filter { $0.key.contains(i) }.values.min() : nil
            return ArrayResult(id: arrays[i].id, azimuth: azimuthOf(i, arrays, best.choice),
                               usedAlternate: best.choice.contains(i), costPrimary: withPrimary, costAlternate: withAlt)
        }
        return Result(panels: panels, arrays: arrayResults, clearness: best.clear, totalCost: best.cost)
    }

    private static func azimuthOf(_ i: Int, _ arrays: [Array], _ choice: Set<Int>) -> Double {
        choice.contains(i) ? arrays[i].alternateAzimuth! : arrays[i].azimuth
    }

    /// One global scale (weather, soiling, inverter efficiency) for all panels, then a cost per
    /// panel × array and the count-constrained assignment.
    static func fitAndAssign(measured: [[Double]], curves: [[Double]], counts: [Int])
        -> (total: Double, assign: [Int?], costs: [[Double]], clear: Double)? {
        let n = measured.count, T = curves.first?.count ?? 0
        guard n > 0, T > 0 else { return nil }
        // Expected array total: count-weighted model curves.
        var model = [Double](repeating: 0, count: T), sumMeasured = [Double](repeating: 0, count: T)
        for (k, c) in curves.enumerated() { for t in 0..<T { model[t] += Double(counts[k]) * c[t] } }
        for row in measured { for t in 0..<T where row[t].isFinite { sumMeasured[t] += row[t] } }
        let mTot = model.reduce(0, +), sTot = sumMeasured.reduce(0, +)
        guard mTot > 0, sTot > 0 else { return nil }
        let scale = sTot / mTot  // kW per (W/m²) for one panel
        let clear = correlation(model, sumMeasured)

        // Normalise by the typical panel energy so costs compare across panels.
        let norm = max(sTot / Double(n), 1e-9)
        var costs = [[Double]](repeating: [Double](repeating: 0, count: curves.count), count: n)
        for i in 0..<n {
            for k in curves.indices {
                var e = 0.0, used = 0
                for t in 0..<T where measured[i][t].isFinite {
                    let d = measured[i][t] - scale * curves[k][t]
                    e += d * d; used += 1
                }
                // Per-sample squared error relative to the mean per-sample panel power.
                let meanP = norm / Double(T)
                costs[i][k] = used > 0 ? (e / Double(used)) / max(meanP * meanP, 1e-12) : 1e6
            }
        }
        // Columns: one per panel slot of each array, padded so the matrix is square.
        var slots: [Int?] = []
        for (k, c) in counts.enumerated() { slots += [Int?](repeating: k, count: max(0, c)) }
        let size = max(n, slots.count)
        let big = (costs.flatMap { $0 }.max() ?? 1) * 4 + 1
        slots += [Int?](repeating: nil, count: size - slots.count)
        var matrix = [[Double]](repeating: [Double](repeating: 0, count: size), count: size)
        for i in 0..<size {
            for j in 0..<size {
                if i >= n { matrix[i][j] = 0 }                       // dummy panel
                else if let k = slots[j] { matrix[i][j] = costs[i][k] }
                else { matrix[i][j] = big }                           // more panels than the drawing
            }
        }
        let cols = hungarian(matrix)
        var assign = [Int?](repeating: nil, count: n)
        var total = 0.0
        for i in 0..<n {
            assign[i] = slots[cols[i]]
            total += matrix[i][cols[i]]
        }
        return (total, assign, costs, clear)
    }

    public static func correlation(_ a: [Double], _ b: [Double]) -> Double {
        let n = Double(min(a.count, b.count))
        guard n > 1 else { return 0 }
        let ma = a.reduce(0, +) / n, mb = b.reduce(0, +) / n
        var sab = 0.0, saa = 0.0, sbb = 0.0
        for i in 0..<Int(n) { sab += (a[i] - ma) * (b[i] - mb); saa += (a[i] - ma) * (a[i] - ma); sbb += (b[i] - mb) * (b[i] - mb) }
        return saa > 0 && sbb > 0 ? sab / (saa * sbb).squareRoot() : 0
    }

    /// Minimum-cost perfect assignment of a square matrix (Hungarian / Kuhn–Munkres, O(n³)).
    /// Returns the column for each row.
    public static func hungarian(_ a: [[Double]]) -> [Int] {
        let n = a.count
        guard n > 0 else { return [] }
        let inf = Double.greatestFiniteMagnitude
        var u = [Double](repeating: 0, count: n + 1), v = [Double](repeating: 0, count: n + 1)
        var p = [Int](repeating: 0, count: n + 1), way = [Int](repeating: 0, count: n + 1)
        for i in 1...n {
            p[0] = i
            var j0 = 0
            var minv = [Double](repeating: inf, count: n + 1)
            var used = [Bool](repeating: false, count: n + 1)
            repeat {
                used[j0] = true
                let i0 = p[j0]
                var delta = inf, j1 = 0
                for j in 1...n where !used[j] {
                    let cur = a[i0 - 1][j - 1] - u[i0] - v[j]
                    if cur < minv[j] { minv[j] = cur; way[j] = j0 }
                    if minv[j] < delta { delta = minv[j]; j1 = j }
                }
                for j in 0...n {
                    if used[j] { u[p[j]] += delta; v[j] -= delta } else { minv[j] -= delta }
                }
                j0 = j1
            } while p[j0] != 0
            repeat {
                let j1 = way[j0]
                p[j0] = p[j1]
                j0 = j1
            } while j0 != 0
        }
        var result = [Int](repeating: 0, count: n)
        for j in 1...n where p[j] > 0 { result[p[j] - 1] = j - 1 }
        return result
    }

    // MARK: Day selection

    /// A day is usable when samples cover from shortly after sunrise to shortly before sunset.
    public static func coversDay(first: Date, last: Date, sunrise: Date, sunset: Date) -> Bool {
        first <= sunrise.addingTimeInterval(90 * 60) && last >= sunset.addingTimeInterval(-60 * 60)
    }
}
