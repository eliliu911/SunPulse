import XCTest
@testable import SunPulseKit

/// Reference values: Meeus, *Astronomical Algorithms* example 47.a; JPL Horizons (observer table,
/// refracted az/el, rise/transit/set with the upper limb on the horizon) for generic cities; NASA
/// GSFC (F. Espenak) lunar eclipse pages for contact times and conjunctions.
final class MoonPositionTests: XCTestCase {
    static func utc(_ s: String) -> Date {
        let f = ISO8601DateFormatter()
        return f.date(from: s)!
    }

    func testMeeusExample47a() {
        // 1992 April 12, 0h TD.
        let T = (2_448_724.5 - 2_451_545) / 36_525
        let m = Moon.geocentric(T)
        XCTAssertEqual(m.lambda, 133.162_655, accuracy: 0.000_01)
        XCTAssertEqual(m.beta, -3.229_126, accuracy: 0.000_01)
        XCTAssertEqual(m.distance, 368_409.7, accuracy: 0.5)
        let n = Moon.nutation(T)
        XCTAssertEqual(m.lambda + n.dpsi, 133.167_265, accuracy: 0.000_2)
        let (ra, dec) = Moon.equatorial(lambda: m.lambda + n.dpsi, beta: m.beta, eps: n.eps)
        XCTAssertEqual(ra, 134.688_470, accuracy: 0.000_5)
        XCTAssertEqual(dec, 13.768_368, accuracy: 0.000_5)
    }

    /// JPL Horizons, refracted apparent azimuth / elevation.
    func testAzimuthAltitudeAgainstHorizons() {
        let cases: [(String, Double, Double, Double, Double)] = [
            // Washington DC (38.89 N, 77.03 W)
            ("2026-11-24T00:00:00Z", 38.89, -77.03, 86.498_671, 33.914_567),
            ("2026-11-24T03:00:00Z", 38.89, -77.03, 125.414_249, 66.839_484),
            ("2026-11-24T06:00:00Z", 38.89, -77.03, 239.860_935, 65.298_068),
            ("2026-11-24T09:00:00Z", 38.89, -77.03, 276.495_011, 32.473_324),
            ("2026-11-24T12:00:00Z", 38.89, -77.03, 301.189_026, 1.340_593),
            // Below the horizon: Horizons' airless value (its refraction model is not meant for −24°).
            ("2026-11-24T18:00:00Z", 38.89, -77.03, 15.113_722, -24.605_556),
            // Sydney (33.87 S, 151.21 E)
            ("2025-06-10T06:00:00Z", -33.87, 151.21, 119.800_286, 2.585_414),
            ("2025-06-10T12:00:00Z", -33.87, 151.21, 70.393_310, 72.787_143),
            ("2025-06-10T18:00:00Z", -33.87, 151.21, 256.215_789, 30.627_705),
            // Reykjavík (64.15 N, 21.94 W)
            ("2027-01-15T00:00:00Z", 64.15, -21.94, 265.933_595, 11.684_838),
            ("2027-01-15T12:00:00Z", 64.15, -21.94, 71.557_405, 4.076_841),
            ("2027-01-15T18:00:00Z", 64.15, -21.94, 158.254_750, 37.363_679),
        ]
        for (t, lat, lon, az, el) in cases {
            let p = Moon.position(at: Self.utc(t), latitude: lat, longitude: lon)
            XCTAssertEqual(p.azimuth, az, accuracy: 0.3, t)
            XCTAssertEqual(p.altitude, el, accuracy: 0.3, t)
        }
    }

    /// JPL Horizons rise / transit / set (to the minute) for Washington DC, local time UTC−5.
    func testRiseSetTransitAgainstHorizons() {
        let tz = TimeZone(secondsFromGMT: -5 * 3600)!
        let lat = 38.89, lon = -77.03
        // 24 Nov 2026 (EST): set 12:12 UT, rise 21:36 UT, no transit that local day.
        let d24 = Moon.day(for: Self.utc("2026-11-24T17:00:00Z"), latitude: lat, longitude: lon, timeZone: tz)
        XCTAssertEqual(d24.set!.timeIntervalSince(Self.utc("2026-11-24T12:12:00Z")), 0, accuracy: 120)
        XCTAssertEqual(d24.rise!.timeIntervalSince(Self.utc("2026-11-24T21:36:00Z")), 0, accuracy: 120)
        XCTAssertNil(d24.transit)
        // 25 Nov 2026: transit 05:29 UT (77.8°), set 13:28 UT, rise 22:36 UT.
        let d25 = Moon.day(for: Self.utc("2026-11-25T17:00:00Z"), latitude: lat, longitude: lon, timeZone: tz)
        XCTAssertEqual(d25.transit!.timeIntervalSince(Self.utc("2026-11-25T05:29:00Z")), 0, accuracy: 120)
        XCTAssertEqual(d25.transitAltitude!, 77.8, accuracy: 0.3)
        XCTAssertEqual(d25.set!.timeIntervalSince(Self.utc("2026-11-25T13:28:00Z")), 0, accuracy: 120)
        XCTAssertEqual(d25.rise!.timeIntervalSince(Self.utc("2026-11-25T22:36:00Z")), 0, accuracy: 120)
        XCTAssertEqual(d25.track.count, 145)
        // 26 Nov 2026: transit 06:36 UT, set 14:35 UT, rise 23:46 UT.
        let d26 = Moon.day(for: Self.utc("2026-11-26T17:00:00Z"), latitude: lat, longitude: lon, timeZone: tz)
        XCTAssertEqual(d26.transit!.timeIntervalSince(Self.utc("2026-11-26T06:36:00Z")), 0, accuracy: 120)
        XCTAssertEqual(d26.set!.timeIntervalSince(Self.utc("2026-11-26T14:35:00Z")), 0, accuracy: 120)
        XCTAssertEqual(d26.rise!.timeIntervalSince(Self.utc("2026-11-26T23:46:00Z")), 0, accuracy: 120)
    }

    /// Full moons: NASA's ecliptic conjunctions (UT) at the 2025–2026 total eclipses.
    func testFullMoonInstants() {
        for s in ["2025-03-14T06:54:33Z", "2025-09-07T18:08:48Z", "2026-03-03T11:37:48Z"] {
            let ref = Self.utc(s)
            let t = Moon.next(.full, after: ref.addingTimeInterval(-5 * 86_400))
            XCTAssertEqual(t.timeIntervalSince(ref), 0, accuracy: 120, s)
            XCTAssertEqual(Moon.phase(at: ref).name, .full)
            XCTAssertGreaterThan(Moon.phase(at: ref).illumination, 0.99)
        }
        // A synodic month later and earlier.
        let f = Self.utc("2026-03-03T11:37:48Z")
        let n = Moon.next(.full, after: f.addingTimeInterval(3600))
        XCTAssertEqual(n.timeIntervalSince(f) / 86_400, 29.53, accuracy: 0.6)
        let p = Moon.previous(.full, before: f.addingTimeInterval(3600))
        XCTAssertEqual(p.timeIntervalSince(f), 0, accuracy: 120)
    }

    func testPhaseNamesAndWaxing() {
        let full = Self.utc("2026-03-03T11:37:48Z")
        let newMoon = Moon.next(.new, after: full)
        XCTAssertEqual(newMoon.timeIntervalSince(full) / 86_400, 14.8, accuracy: 1.2)
        XCTAssertLessThan(Moon.phase(at: newMoon).illumination, 0.01)
        XCTAssertEqual(Moon.phase(at: newMoon).name, .new)
        let fq = Moon.next(.firstQuarter, after: newMoon)
        XCTAssertEqual(Moon.phase(at: fq).illumination, 0.5, accuracy: 0.02)
        XCTAssertEqual(Moon.phase(at: fq).name, .firstQuarter)
        XCTAssertTrue(Moon.phase(at: fq).waxing)
        XCTAssertEqual(Moon.phase(at: newMoon.addingTimeInterval(3 * 86_400)).name, .waxingCrescent)
        XCTAssertEqual(Moon.phase(at: fq.addingTimeInterval(4 * 86_400)).name, .waxingGibbous)
        XCTAssertEqual(Moon.phase(at: full.addingTimeInterval(4 * 86_400)).name, .waningGibbous)
        XCTAssertFalse(Moon.phase(at: full.addingTimeInterval(4 * 86_400)).waxing)
        XCTAssertEqual(Moon.phase(at: full.addingTimeInterval(11 * 86_400)).name, .waningCrescent)
        XCTAssertEqual(Moon.age(at: fq), Moon.next(.firstQuarter, after: newMoon).timeIntervalSince(newMoon) / 86_400, accuracy: 0.01)
    }

    /// NASA GSFC contact times (UT) for three total eclipses and a penumbral one.
    func testEclipsesAgainstNASA() {
        typealias C = (p1: String, u1: String?, u2: String?, g: String, u3: String?, u4: String?, p4: String, kind: Moon.Eclipse.Kind, umag: Double)
        let cases: [C] = [
            ("2025-03-14T03:57:24Z", "2025-03-14T05:09:33Z", "2025-03-14T06:25:59Z", "2025-03-14T06:58:42Z",
             "2025-03-14T07:31:23Z", "2025-03-14T08:47:48Z", "2025-03-14T10:00:01Z", .total, 1.1784),
            ("2025-09-07T15:28:21Z", "2025-09-07T16:27:02Z", "2025-09-07T17:30:41Z", "2025-09-07T18:11:43Z",
             "2025-09-07T18:52:47Z", "2025-09-07T19:56:26Z", "2025-09-07T20:55:00Z", .total, 1.3619),
            ("2026-03-03T08:44:22Z", "2026-03-03T09:50:00Z", "2026-03-03T11:04:26Z", "2026-03-03T11:33:37Z",
             "2026-03-03T12:02:45Z", "2026-03-03T13:17:10Z", "2026-03-03T14:22:59Z", .total, 1.1507),
            ("2027-02-20T21:12:20Z", nil, nil, "2027-02-20T23:12:51Z", nil, nil, "2027-02-21T01:13:19Z", .penumbral, -0.0569),
        ]
        func near(_ a: Date?, _ b: String?, _ label: String) {
            guard let b else { XCTAssertNil(a, label); return }
            guard let a else { return XCTFail("missing \(label)") }
            XCTAssertEqual(a.timeIntervalSince(Self.utc(b)), 0, accuracy: 300, label)
        }
        for c in cases {
            let e = Moon.nextEclipse(after: Self.utc(c.g).addingTimeInterval(-20 * 86_400))
            XCTAssertNotNil(e, c.g)
            guard let e else { continue }
            XCTAssertEqual(e.kind, c.kind, c.g)
            XCTAssertEqual(e.umbralMagnitude, c.umag, accuracy: 0.02, c.g)
            near(e.p1, c.p1, "P1 " + c.g); near(e.u1, c.u1, "U1 " + c.g); near(e.u2, c.u2, "U2 " + c.g)
            near(e.greatest, c.g, "greatest " + c.g)
            near(e.u3, c.u3, "U3 " + c.g); near(e.u4, c.u4, "U4 " + c.g); near(e.p4, c.p4, "P4 " + c.g)
        }
        // In progress: still "next" until it ends; afterwards the following one.
        let mid = Self.utc("2026-03-03T11:33:37Z")
        XCTAssertTrue(Moon.nextEclipse(after: mid)!.inProgress(at: mid))
        let after = Moon.nextEclipse(after: Self.utc("2026-03-03T15:00:00Z"))!
        XCTAssertGreaterThan(after.greatest, Self.utc("2026-04-01T00:00:00Z"))
        // No eclipse at an ordinary full moon (2026-11-24).
        XCTAssertNil(Moon.eclipse(nearFullMoon: Moon.next(.full, after: Self.utc("2026-11-20T00:00:00Z"))))
    }

    func testRefraction() {
        XCTAssertEqual(Moon.refraction(0) * 60, 29, accuracy: 1.5) // Saemundsson at the horizon
        XCTAssertEqual(Moon.refraction(45) * 60, 1.0, accuracy: 0.1)
        XCTAssertEqual(Moon.refraction(-5), 0)
    }
}
