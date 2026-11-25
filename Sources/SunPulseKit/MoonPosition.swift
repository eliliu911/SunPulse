import Foundation

/// The moon as seen from the site: position (Meeus, *Astronomical Algorithms*, ch. 47, the full
/// 60 + 60 term ELP-2000/82 truncation), parallax to the observer (ch. 40), refraction (ch. 16),
/// moonrise / moonset / transit, phase and illumination (ch. 48), the instants of new and full
/// moon, and lunar eclipses (ch. 54's criterion, worked out geometrically from the shadow). Pure
/// local computation: the location never leaves the Mac.
///
/// Accuracy: about 10″ in longitude and 4″ in latitude for the geocentric moon; position from the
/// site well under 0.1°, rise and set within a minute, eclipse contacts within a couple of minutes.
public enum Moon {
    // MARK: Public types

    public struct Position: Equatable, Sendable {
        /// Degrees clockwise from true north.
        public var azimuth: Double
        /// Apparent altitude of the centre (with atmospheric refraction), degrees.
        public var altitude: Double
        /// Altitude without refraction (topocentric), degrees.
        public var geometricAltitude: Double
        /// Earth–moon distance (centres), km.
        public var distanceKm: Double
        /// Where the lit limb points, degrees counter-clockwise from the direction to the zenith
        /// (as the observer sees the disc). 90 = toward the left of the disc.
        public var brightLimb: Double
        public var isUp: Bool { altitude > -0.3 }
    }

    public enum PhaseName: String, CaseIterable, Sendable {
        case new, waxingCrescent, firstQuarter, waxingGibbous, full, waningGibbous, lastQuarter, waningCrescent
    }

    public struct Phase: Equatable, Sendable {
        /// Illuminated fraction of the disc, 0…1.
        public var illumination: Double
        public var waxing: Bool
        /// Moon's longitude minus the sun's, 0…360 (0 new, 90 first quarter, 180 full, 270 last quarter).
        public var elongation: Double
        public var name: PhaseName
    }

    /// The four principal phases (targets of `elongation`).
    public enum Quarter: Double, Sendable { case new = 0, firstQuarter = 90, full = 180, lastQuarter = 270 }

    public struct Day: Equatable, Sendable {
        public struct Sample: Equatable, Sendable { public var time: Date; public var azimuth: Double; public var altitude: Double }
        public var rise: Date?
        public var set: Date?
        /// Upper transit (highest point) on that day, and the altitude there.
        public var transit: Date?
        public var transitAltitude: Double?
        /// Every 10 minutes from local midnight to the next.
        public var track: [Sample]
    }

    public struct Eclipse: Equatable, Sendable {
        public enum Kind: String, Sendable { case penumbral, partial, total }
        public var kind: Kind
        /// Penumbral contacts (start / end of the eclipse).
        public var p1: Date
        public var p4: Date
        /// Umbral contacts (partial phase), nil for a penumbral eclipse.
        public var u1: Date?
        public var u4: Date?
        /// Totality, nil unless total.
        public var u2: Date?
        public var u3: Date?
        public var greatest: Date
        public var umbralMagnitude: Double
        public var penumbralMagnitude: Double
        public func inProgress(at d: Date) -> Bool { d >= p1 && d <= p4 }
    }

    // MARK: Position

    public static func position(at date: Date, latitude: Double, longitude: Double) -> Position {
        let jd = julianDay(date), jde = jd + deltaT(date) / 86_400
        let T = (jde - 2_451_545) / 36_525
        let m = geocentric(T)
        let nut = nutation(T)
        let lam = m.lambda + nut.dpsi
        let (ra, dec) = equatorial(lambda: lam, beta: m.beta, eps: nut.eps)
        let theta = siderealTime(jd: jd, dpsi: nut.dpsi, eps: nut.eps)
        let H = theta + longitude - ra
        // Parallax (observer at sea level).
        let phi = latitude * rad
        let u = atan(0.99664719 * tan(phi))
        let rs = 0.99664719 * sin(u), rc = cos(u)
        let sinPi = 6_378.14 / m.distance
        let dAlpha = atan2(-rc * sinPi * sin(H * rad), cos(dec * rad) - rc * sinPi * cos(H * rad))
        let decT = atan2((sin(dec * rad) - rs * sinPi) * cos(dAlpha), cos(dec * rad) - rc * sinPi * cos(H * rad))
        let Ht = H * rad - dAlpha
        let alt = asin(sin(phi) * sin(decT) + cos(phi) * cos(decT) * cos(Ht)) / rad
        let az = norm(atan2(sin(Ht), cos(Ht) * sin(phi) - tan(decT) * cos(phi)) / rad + 180)
        // Bright limb: position angle of the sun from the moon (ch. 48), minus the parallactic angle.
        let s = sun(T)
        let (sra, sdec) = equatorial(lambda: s.lambda + nut.dpsi, beta: 0, eps: nut.eps)
        let a0 = sra * rad, d0 = sdec * rad, a = ra * rad + dAlpha
        let chi = atan2(cos(d0) * sin(a0 - a), sin(d0) * cos(decT) - cos(d0) * sin(decT) * cos(a0 - a))
        let q = atan2(sin(Ht), tan(phi) * cos(decT) - sin(decT) * cos(Ht))
        return Position(azimuth: az, altitude: alt + refraction(alt), geometricAltitude: alt,
                        distanceKm: m.distance, brightLimb: norm((chi - q) / rad))
    }

    /// Saemundsson's formula (ch. 16), degrees to add to a true altitude; 10 °C, 1010 hPa.
    public static func refraction(_ h: Double) -> Double {
        guard h > -1.5 else { return 0 }
        let hh = max(h, -1)
        return 1.02 / tan((hh + 10.3 / (hh + 5.11)) * rad) / 60
    }

    // MARK: Phase

    public static func phase(at date: Date) -> Phase {
        let T = (julianDay(date) + deltaT(date) / 86_400 - 2_451_545) / 36_525
        let m = geocentric(T), s = sun(T)
        let e = norm(m.lambda - s.lambda)
        let psi = acos(cos(m.beta * rad) * cos(e * rad))
        let R = s.r * 149_597_870.7
        let i = atan2(R * sin(psi), m.distance - R * cos(psi))
        let k = (1 + cos(i)) / 2
        return Phase(illumination: k, waxing: e < 180, elongation: e, name: name(elongation: e))
    }

    /// Principal phases are named within ±12° of elongation (about a day either side).
    public static func name(elongation e: Double) -> PhaseName {
        let w = 12.0
        switch norm(e) {
        case ..<w: return .new
        case ..<(90 - w): return .waxingCrescent
        case ..<(90 + w): return .firstQuarter
        case ..<(180 - w): return .waxingGibbous
        case ..<(180 + w): return .full
        case ..<(270 - w): return .waningGibbous
        case ..<(270 + w): return .lastQuarter
        case ..<(360 - w): return .waningCrescent
        default: return .new
        }
    }

    /// The next instant (after `date`) the moon reaches `quarter`.
    public static func next(_ quarter: Quarter, after date: Date) -> Date {
        let e = phase(at: date).elongation
        var gap = norm(quarter.rawValue - e)
        if gap < 0.01 { gap += 360 }
        return solveElongation(quarter.rawValue, near: date.addingTimeInterval(gap / 12.190_749 * 86_400))
    }

    /// The last instant (at or before `date`) the moon reached `quarter`.
    public static func previous(_ quarter: Quarter, before date: Date) -> Date {
        let e = phase(at: date).elongation
        let gap = norm(e - quarter.rawValue)
        return solveElongation(quarter.rawValue, near: date.addingTimeInterval(-gap / 12.190_749 * 86_400))
    }

    /// Days since the last new moon.
    public static func age(at date: Date) -> Double {
        date.timeIntervalSince(previous(.new, before: date)) / 86_400
    }

    private static func elongation(_ d: Date) -> Double {
        let T = (julianDay(d) + deltaT(d) / 86_400 - 2_451_545) / 36_525
        return norm(geocentric(T).lambda - sun(T).lambda)
    }

    private static func solveElongation(_ target: Double, near guess: Date) -> Date {
        var t = guess
        for _ in 0..<8 {
            let err = wrap180(elongation(t) - target)
            let rate = wrap180(elongation(t.addingTimeInterval(3_600)) - elongation(t)) // degrees per hour
            guard abs(rate) > 1e-6 else { break }
            let dt = -err / rate * 3_600
            t = t.addingTimeInterval(dt)
            if abs(dt) < 1 { break }
        }
        return t
    }

    // MARK: Rise, set, transit

    /// Moonrise, moonset and transit on the calendar day of `date` in `timeZone`, plus the path.
    /// Rise / set: upper limb on the horizon with 34′ refraction (as USNO and most almanacs).
    /// A day can have no rise or no set (the moon rises about 50 minutes later each day).
    public static func day(for date: Date, latitude: Double, longitude: Double, timeZone: TimeZone) -> Day {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let start = cal.startOfDay(for: date)
        let end = cal.date(byAdding: .day, value: 1, to: start) ?? start.addingTimeInterval(86_400)
        func pos(_ t: Date) -> Position { position(at: t, latitude: latitude, longitude: longitude) }
        // Rise / set function: geometric altitude minus the standard altitude of the event.
        func f(_ t: Date) -> Double {
            let p = pos(t)
            let sd = asin(1_737.4 / p.distanceKm) / rad
            return p.geometricAltitude + 34.0 / 60 + sd
        }
        let step: TimeInterval = 600
        var times: [Date] = []
        var t = start
        while t < end { times.append(t); t = t.addingTimeInterval(step) }
        times.append(end)
        let positions = times.map(pos)
        var rise: Date?, set: Date?, transit: Date?
        var prevF = f(times[0])
        for i in 1..<times.count {
            let curF = f(times[i])
            if prevF <= 0, curF > 0, rise == nil { rise = bisect(times[i - 1], times[i], f) }
            if prevF > 0, curF <= 0, set == nil { set = bisect(times[i - 1], times[i], f) }
            prevF = curF
        }
        // Transit: the hour angle goes through 0 (azimuth through the meridian above the pole side).
        func h(_ t: Date) -> Double { hourAngle(at: t, longitude: longitude) }
        for i in 1..<times.count where transit == nil {
            let a = h(times[i - 1]), b = h(times[i])
            if a < 0, b >= 0, b - a < 90 { transit = bisect(times[i - 1], times[i], h) }
        }
        let samples = zip(times, positions).map { Day.Sample(time: $0, azimuth: $1.azimuth, altitude: $1.altitude) }
        return Day(rise: rise, set: set, transit: transit, transitAltitude: transit.map { pos($0).altitude }, track: samples)
    }

    /// Geocentric hour angle of the moon, −180…180 degrees.
    static func hourAngle(at date: Date, longitude: Double) -> Double {
        let jd = julianDay(date)
        let T = (jd + deltaT(date) / 86_400 - 2_451_545) / 36_525
        let m = geocentric(T), nut = nutation(T)
        let (ra, _) = equatorial(lambda: m.lambda + nut.dpsi, beta: m.beta, eps: nut.eps)
        return wrap180(siderealTime(jd: jd, dpsi: nut.dpsi, eps: nut.eps) + longitude - ra)
    }

    private static func bisect(_ a: Date, _ b: Date, _ f: (Date) -> Double) -> Date {
        var lo = a, hi = b
        let up = f(a) < f(b)
        for _ in 0..<14 { // 600 s / 2^14 ≈ 0.04 s
            let mid = lo.addingTimeInterval(hi.timeIntervalSince(lo) / 2)
            if (f(mid) < 0) == up { lo = mid } else { hi = mid }
        }
        return lo.addingTimeInterval(hi.timeIntervalSince(lo) / 2)
    }

    // MARK: Eclipses

    /// The first lunar eclipse that has not ended by `date` (an eclipse in progress counts),
    /// looking at most `lunations` full moons ahead.
    public static func nextEclipse(after date: Date, lunations: Int = 14) -> Eclipse? {
        var full = next(.full, after: date.addingTimeInterval(-6 * 3_600))
        for _ in 0..<lunations {
            if let e = eclipse(nearFullMoon: full), e.p4 > date { return e }
            full = next(.full, after: full.addingTimeInterval(86_400))
        }
        return nil
    }

    /// The eclipse at the full moon `full`, if any. The shadow radii follow Danjon (the Earth's
    /// radius enlarged by 1/85 for the atmosphere, oblateness at 45°), as NASA's canon does.
    public static func eclipse(nearFullMoon full: Date) -> Eclipse? {
        func g(_ d: Date) -> Shadow { shadow(at: d) }
        // Greatest eclipse: least separation from the shadow axis, within ±4 h of full moon.
        var best = full, bestD = Double.infinity
        var t = full.addingTimeInterval(-4 * 3_600)
        while t <= full.addingTimeInterval(4 * 3_600) {
            let d = g(t).separation
            if d < bestD { bestD = d; best = t }
            t = t.addingTimeInterval(300)
        }
        var lo = best.addingTimeInterval(-300), hi = best.addingTimeInterval(300)
        for _ in 0..<40 {
            let a = lo.addingTimeInterval(hi.timeIntervalSince(lo) / 3), b = hi.addingTimeInterval(-hi.timeIntervalSince(lo) / 3)
            if g(a).separation < g(b).separation { hi = b } else { lo = a }
        }
        let greatest = lo.addingTimeInterval(hi.timeIntervalSince(lo) / 2)
        let s = g(greatest)
        let penMag = (s.penumbra + s.moonRadius - s.separation) / (2 * s.moonRadius)
        let umbMag = (s.umbra + s.moonRadius - s.separation) / (2 * s.moonRadius)
        guard penMag > 0 else { return nil }
        // Contacts: separation equals a radius sum / difference on either side of greatest eclipse.
        func contact(_ radius: (Shadow) -> Double, before: Bool) -> Date {
            let far = greatest.addingTimeInterval(before ? -6 * 3_600 : 6 * 3_600)
            return bisect(before ? far : greatest, before ? greatest : far) { d in
                let x = g(d); return before ? x.separation - radius(x) : radius(x) - x.separation
            }
        }
        let pen: (Shadow) -> Double = { $0.penumbra + $0.moonRadius }
        let umb: (Shadow) -> Double = { $0.umbra + $0.moonRadius }
        let tot: (Shadow) -> Double = { $0.umbra - $0.moonRadius }
        let kind: Eclipse.Kind = umbMag >= 1 ? .total : umbMag > 0 ? .partial : .penumbral
        return Eclipse(kind: kind,
                       p1: contact(pen, before: true), p4: contact(pen, before: false),
                       u1: umbMag > 0 ? contact(umb, before: true) : nil, u4: umbMag > 0 ? contact(umb, before: false) : nil,
                       u2: kind == .total ? contact(tot, before: true) : nil, u3: kind == .total ? contact(tot, before: false) : nil,
                       greatest: greatest, umbralMagnitude: umbMag, penumbralMagnitude: penMag)
    }

    private struct Shadow { var separation, umbra, penumbra, moonRadius: Double } // degrees

    private static func shadow(at d: Date) -> Shadow {
        let T = (julianDay(d) + deltaT(d) / 86_400 - 2_451_545) / 36_525
        let m = geocentric(T), s = sun(T)
        // Shadow axis: opposite the (light-time corrected) sun, on the ecliptic.
        let dl = (m.lambda - (s.lambda + 180)) * rad, b = m.beta * rad
        let sep = acos(min(1, cos(b) * cos(dl))) / rad
        let piM = asin(6_378.14 / m.distance) / rad
        let piS = 8.794 / 3_600 / s.r
        let sS = 959.63 / 3_600 / s.r
        let piE = 0.998_340 * piM * (1 + 1.0 / 85)
        let sM = asin(1_737.4 / m.distance) / rad
        return Shadow(separation: sep, umbra: piE - sS + piS, penumbra: piE + sS + piS, moonRadius: sM)
    }

    // MARK: Meeus ch. 47

    struct Ecliptic { var lambda, beta, distance: Double }

    static func geocentric(_ T: Double) -> Ecliptic {
        let T2 = T * T, T3 = T2 * T, T4 = T3 * T
        let Lp = norm(218.316_447_7 + 481_267.881_234_21 * T - 0.001_578_6 * T2 + T3 / 538_841 - T4 / 65_194_000)
        let D = norm(297.850_192_1 + 445_267.111_403_4 * T - 0.001_881_9 * T2 + T3 / 545_868 - T4 / 113_065_000)
        let M = norm(357.529_109_2 + 35_999.050_290_9 * T - 0.000_153_6 * T2 + T3 / 24_490_000)
        let Mp = norm(134.963_396_4 + 477_198.867_505_5 * T + 0.008_741_4 * T2 + T3 / 69_699 - T4 / 14_712_000)
        let F = norm(93.272_095_0 + 483_202.017_523_3 * T - 0.003_653_9 * T2 - T3 / 3_526_000 + T4 / 863_310_000)
        let A1 = norm(119.75 + 131.849 * T), A2 = norm(53.09 + 479_264.290 * T), A3 = norm(313.45 + 481_266.484 * T)
        let E = 1 - 0.002_516 * T - 0.000_007_4 * T2
        func e(_ m: Int) -> Double { m == 0 ? 1 : abs(m) == 1 ? E : E * E }
        var sl = 0.0, sr = 0.0, sb = 0.0
        for r in lr {
            let arg = (Double(r.0) * D + Double(r.1) * M + Double(r.2) * Mp + Double(r.3) * F) * rad
            sl += Double(r.4) * e(r.1) * sin(arg)
            sr += Double(r.5) * e(r.1) * cos(arg)
        }
        for r in bt {
            let arg = (Double(r.0) * D + Double(r.1) * M + Double(r.2) * Mp + Double(r.3) * F) * rad
            sb += Double(r.4) * e(r.1) * sin(arg)
        }
        sl += 3_958 * sin(A1 * rad) + 1_962 * sin((Lp - F) * rad) + 318 * sin(A2 * rad)
        sb += -2_235 * sin(Lp * rad) + 382 * sin(A3 * rad) + 175 * sin((A1 - F) * rad) + 175 * sin((A1 + F) * rad)
            + 127 * sin((Lp - Mp) * rad) - 115 * sin((Lp + Mp) * rad)
        return Ecliptic(lambda: norm(Lp + sl / 1_000_000), beta: sb / 1_000_000, distance: 385_000.56 + sr / 1_000)
    }

    // Table 47.A: D, M, M′, F, Σl (1e-6°), Σr (1e-3 km).
    static let lr: [(Int, Int, Int, Int, Int, Int)] = [
        (0, 0, 1, 0, 6_288_774, -20_905_355), (2, 0, -1, 0, 1_274_027, -3_699_111), (2, 0, 0, 0, 658_314, -2_955_968),
        (0, 0, 2, 0, 213_618, -569_925), (0, 1, 0, 0, -185_116, 48_888), (0, 0, 0, 2, -114_332, -3_149),
        (2, 0, -2, 0, 58_793, 246_158), (2, -1, -1, 0, 57_066, -152_138), (2, 0, 1, 0, 53_322, -170_733),
        (2, -1, 0, 0, 45_758, -204_586), (0, 1, -1, 0, -40_923, -129_620), (1, 0, 0, 0, -34_720, 108_743),
        (0, 1, 1, 0, -30_383, 104_755), (2, 0, 0, -2, 15_327, 10_321), (0, 0, 1, 2, -12_528, 0),
        (0, 0, 1, -2, 10_980, 79_661), (4, 0, -1, 0, 10_675, -34_782), (0, 0, 3, 0, 10_034, -23_210),
        (4, 0, -2, 0, 8_548, -21_636), (2, 1, -1, 0, -7_888, 24_208), (2, 1, 0, 0, -6_766, 30_824),
        (1, 0, -1, 0, -5_163, -8_379), (1, 1, 0, 0, 4_987, -16_675), (2, -1, 1, 0, 4_036, -12_831),
        (2, 0, 2, 0, 3_994, -10_445), (4, 0, 0, 0, 3_861, -11_650), (2, 0, -3, 0, 3_665, 14_403),
        (0, 1, -2, 0, -2_689, -7_003), (2, 0, -1, 2, -2_602, 0), (2, -1, -2, 0, 2_390, 10_056),
        (1, 0, 1, 0, -2_348, 6_322), (2, -2, 0, 0, 2_236, -9_884), (0, 1, 2, 0, -2_120, 5_751),
        (0, 2, 0, 0, -2_069, 0), (2, -2, -1, 0, 2_048, -4_950), (2, 0, 1, -2, -1_773, 4_130),
        (2, 0, 0, 2, -1_595, 0), (4, -1, -1, 0, 1_215, -3_958), (0, 0, 2, 2, -1_110, 0),
        (3, 0, -1, 0, -892, 3_258), (2, 1, 1, 0, -810, 2_616), (4, -1, -2, 0, 759, -1_897),
        (0, 2, -1, 0, -713, -2_117), (2, 2, -1, 0, -700, 2_354), (2, 1, -2, 0, 691, 0),
        (2, -1, 0, -2, 596, 0), (4, 0, 1, 0, 549, -1_423), (0, 0, 4, 0, 537, -1_117),
        (4, -1, 0, 0, 520, -1_571), (1, 0, -2, 0, -487, -1_739), (2, 1, 0, -2, -399, 0),
        (0, 0, 2, -2, -381, -4_421), (1, 1, 1, 0, 351, 0), (3, 0, -2, 0, -340, 0),
        (4, 0, -3, 0, 330, 0), (2, -1, 2, 0, 327, 0), (0, 2, 1, 0, -323, 1_165),
        (1, 1, -1, 0, 299, 0), (2, 0, 3, 0, 294, 0), (2, 0, -1, -2, 0, 8_752),
    ]

    // Table 47.B: D, M, M′, F, Σb (1e-6°).
    static let bt: [(Int, Int, Int, Int, Int)] = [
        (0, 0, 0, 1, 5_128_122), (0, 0, 1, 1, 280_602), (0, 0, 1, -1, 277_693), (2, 0, 0, -1, 173_237),
        (2, 0, -1, 1, 55_413), (2, 0, -1, -1, 46_271), (2, 0, 0, 1, 32_573), (0, 0, 2, 1, 17_198),
        (2, 0, 1, -1, 9_266), (0, 0, 2, -1, 8_822), (2, -1, 0, -1, 8_216), (2, 0, -2, -1, 4_324),
        (2, 0, 1, 1, 4_200), (2, 1, 0, -1, -3_359), (2, -1, -1, 1, 2_463), (2, -1, 0, 1, 2_211),
        (2, -1, -1, -1, 2_065), (0, 1, -1, -1, -1_870), (4, 0, -1, -1, 1_828), (0, 1, 0, 1, -1_794),
        (0, 0, 0, 3, -1_749), (0, 1, -1, 1, -1_565), (1, 0, 0, 1, -1_491), (0, 1, 1, 1, -1_475),
        (0, 1, 1, -1, -1_410), (0, 1, 0, -1, -1_344), (1, 0, 0, -1, -1_335), (0, 0, 3, 1, 1_107),
        (4, 0, 0, -1, 1_021), (4, 0, -1, 1, 833), (0, 0, 1, -3, 777), (4, 0, -2, 1, 671),
        (2, 0, 0, -3, 607), (2, 0, 2, -1, 596), (2, -1, 1, -1, 491), (2, 0, -2, 1, -451),
        (0, 0, 3, -1, 439), (2, 0, 2, 1, 422), (2, 0, -3, -1, 421), (2, 1, -1, 1, -366),
        (2, 1, 0, 1, -351), (4, 0, 0, 1, 331), (2, -1, 1, 1, 315), (2, -2, 0, -1, 302),
        (0, 0, 1, 3, -283), (2, 1, 1, -1, -229), (1, 1, 0, -1, 223), (1, 1, 0, 1, 223),
        (0, 1, -2, -1, -220), (2, 1, -1, -1, -220), (1, 0, 1, 1, -185), (2, -1, -2, -1, 181),
        (0, 1, 2, 1, -177), (4, 0, -2, -1, 176), (4, -1, -1, -1, 166), (1, 0, 1, -1, -164),
        (4, 0, 1, -1, 132), (1, 0, -1, -1, -119), (4, -1, 0, -1, 115), (2, -2, 0, 1, 107),
    ]

    // MARK: Sun, nutation, time

    /// Apparent geocentric longitude of the sun (degrees, without nutation; ch. 25) and its distance (AU).
    static func sun(_ T: Double) -> (lambda: Double, r: Double) {
        let L0 = 280.466_46 + 36_000.769_83 * T + 0.000_303_2 * T * T
        let M = 357.529_11 + 35_999.050_29 * T - 0.000_153_7 * T * T
        let e = 0.016_708_634 - 0.000_042_037 * T - 0.000_000_126_7 * T * T
        let C = (1.914_602 - 0.004_817 * T - 0.000_014 * T * T) * sin(M * rad)
            + (0.019_993 - 0.000_101 * T) * sin(2 * M * rad) + 0.000_289 * sin(3 * M * rad)
        let v = M + C
        let R = 1.000_001_018 * (1 - e * e) / (1 + e * cos(v * rad))
        return (norm(L0 + C - 20.4898 / 3_600 / R), R)
    }

    struct Nutation { var dpsi, eps: Double } // degrees

    static func nutation(_ T: Double) -> Nutation {
        let om = (125.044_52 - 1_934.136_261 * T) * rad
        let L = (280.4665 + 36_000.7698 * T) * rad, Lp = (218.3165 + 481_267.8813 * T) * rad
        let dpsi = (-17.20 * sin(om) - 1.32 * sin(2 * L) - 0.23 * sin(2 * Lp) + 0.21 * sin(2 * om)) / 3_600
        let deps = (9.20 * cos(om) + 0.57 * cos(2 * L) + 0.10 * cos(2 * Lp) - 0.09 * cos(2 * om)) / 3_600
        let eps0 = 23.439_291_1 - (46.8150 * T + 0.000_59 * T * T - 0.001_813 * T * T * T) / 3_600
        return Nutation(dpsi: dpsi, eps: eps0 + deps)
    }

    static func equatorial(lambda: Double, beta: Double, eps: Double) -> (ra: Double, dec: Double) {
        let l = lambda * rad, b = beta * rad, e = eps * rad
        let ra = atan2(sin(l) * cos(e) - tan(b) * sin(e), cos(l)) / rad
        let dec = asin(sin(b) * cos(e) + cos(b) * sin(e) * sin(l)) / rad
        return (norm(ra), dec)
    }

    /// Apparent sidereal time at Greenwich, degrees.
    static func siderealTime(jd: Double, dpsi: Double, eps: Double) -> Double {
        let T = (jd - 2_451_545) / 36_525
        let mean = 280.460_618_37 + 360.985_647_366_29 * (jd - 2_451_545) + 0.000_387_933 * T * T - T * T * T / 38_710_000
        return norm(mean + dpsi * cos(eps * rad))
    }

    public static func julianDay(_ d: Date) -> Double { d.timeIntervalSince1970 / 86_400 + 2_440_587.5 }

    /// TT − UT1 in seconds (IERS values; about 69 s since 2017, flat in recent years).
    static func deltaT(_ d: Date) -> Double {
        let y = 1970 + d.timeIntervalSince1970 / 31_557_600
        switch y {
        case ..<2000: return 63.8
        case ..<2017: return 63.8 + (y - 2000) * (69.0 - 63.8) / 17
        default: return 69.2
        }
    }

    static let rad = Double.pi / 180
    static func norm(_ x: Double) -> Double { let r = x.truncatingRemainder(dividingBy: 360); return r < 0 ? r + 360 : r }
    static func wrap180(_ x: Double) -> Double { let r = norm(x); return r > 180 ? r - 360 : r }
}
