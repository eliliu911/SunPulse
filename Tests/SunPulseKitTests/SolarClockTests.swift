import XCTest
@testable import SunPulseKit

/// Reference times from timeanddate.com (NOAA-equivalent, refraction included), tolerance 2 min.
final class SolarClockTests: XCTestCase {
    func local(_ s: String, _ tz: String) -> Date {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: tz)
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f.date(from: s)!
    }

    func near(_ a: Date?, _ b: Date, _ what: String, file: StaticString = #filePath, line: UInt = #line) {
        guard let a else { return XCTFail("\(what) missing", file: file, line: line) }
        XCTAssertLessThanOrEqual(abs(a.timeIntervalSince(b)), 120, "\(what): \(a) vs \(b)", file: file, line: line)
    }

    func check(_ day: String, lat: Double, lon: Double, tz: String,
               rise: String, set: String, noon: String, dawn: String, dusk: String) {
        let d = SolarClock.day(for: local(day + " 12:00", tz), latitude: lat, longitude: lon, timeZone: TimeZone(identifier: tz)!)
        XCTAssertEqual(d.kind, .normal)
        near(d.sunrise, local(day + " " + rise, tz), "sunrise")
        near(d.sunset, local(day + " " + set, tz), "sunset")
        near(d.solarNoon, local(day + " " + noon, tz), "noon")
        near(d.civilDawn, local(day + " " + dawn, tz), "civil dawn")
        near(d.civilDusk, local(day + " " + dusk, tz), "civil dusk")
    }

    func testLondonSummerSolstice() {
        check("2026-06-21", lat: 51.5, lon: -0.1333, tz: "Europe/London",
              rise: "04:43", set: "21:21", noon: "13:02", dawn: "03:55", dusk: "22:09")
    }

    func testSydneyDecember() {
        check("2026-12-21", lat: -33.8667, lon: 151.2, tz: "Australia/Sydney",
              rise: "05:40", set: "20:05", noon: "12:53", dawn: "05:11", dusk: "20:34")
    }

    func testNewYorkEquinox() {
        check("2026-03-20", lat: 40.7167, lon: -74.0167, tz: "America/New_York",
              rise: "06:59", set: "19:08", noon: "13:03", dawn: "06:32", dusk: "19:35")
    }

    func testPolarDayAndNight() {
        let tz = TimeZone(identifier: "Europe/Oslo")!
        let summer = SolarClock.day(for: local("2026-06-21 12:00", "Europe/Oslo"), latitude: 69.65, longitude: 18.95, timeZone: tz)
        XCTAssertEqual(summer.kind, .midnightSun)
        XCTAssertNil(summer.sunrise)
        XCTAssertTrue(SolarClock.isUp(at: local("2026-06-21 00:30", "Europe/Oslo"), latitude: 69.65, longitude: 18.95))

        let winter = SolarClock.day(for: local("2026-12-21 12:00", "Europe/Oslo"), latitude: 69.65, longitude: 18.95, timeZone: tz)
        XCTAssertEqual(winter.kind, .polarNight)
        XCTAssertNil(winter.sunset)
        near(winter.solarNoon, local("2026-12-21 11:42", "Europe/Oslo"), "noon")
        near(winter.civilDawn, local("2026-12-21 09:31", "Europe/Oslo"), "civil dawn")
        XCTAssertFalse(SolarClock.isUp(at: winter.solarNoon, latitude: 69.65, longitude: 18.95))
        // timeanddate shows −2.3° apparent (refraction ≈ +0.7° near the horizon); geometric ≈ −3.0°.
        XCTAssertEqual(SolarClock.elevation(at: winter.solarNoon, latitude: 69.65, longitude: 18.95), -3.0, accuracy: 0.3)
    }

    func testElevationAtNoon() {
        // London solstice noon altitude 61.9° (refraction-free value is within ~0.05°).
        let noon = local("2026-06-21 13:02", "Europe/London")
        XCTAssertEqual(SolarClock.elevation(at: noon, latitude: 51.5, longitude: -0.1333), 61.9, accuracy: 0.2)
    }
}

final class DayPhaseTests: XCTestCase {
    let tz = TimeZone(identifier: "Europe/London")!
    func at(_ s: String) -> Date {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = tz
        f.dateFormat = "yyyy-MM-dd HH:mm"; return f.date(from: s)!
    }
    func phase(_ s: String, pv: Double = 3) -> DayPhase {
        DayPhase.current(at: at(s), latitude: 51.5, longitude: -0.13, timeZone: tz, pvKW: pv, ratedKW: 6)
    }

    func testPhasesWithLocation() {
        XCTAssertEqual(phase("2026-06-21 02:00", pv: 0), .night)
        XCTAssertEqual(phase("2026-06-21 04:30"), .sunrise)
        XCTAssertEqual(phase("2026-06-21 05:05"), .sunrise)
        XCTAssertEqual(phase("2026-06-21 13:00"), .day)
        XCTAssertEqual(phase("2026-06-21 21:40"), .sunset)
        XCTAssertEqual(phase("2026-06-21 23:00", pv: 0), .night)
        // Never a moon while the array produces (a location that is slightly off).
        XCTAssertEqual(phase("2026-06-21 02:00", pv: 0.5), .sunrise)
        XCTAssertEqual(phase("2026-06-21 23:00", pv: 0.5), .sunset)
        XCTAssertEqual(DayPhase.night.symbol, "moon.stars.fill")
    }

    func testPowerFallbackWithoutLocation() {
        XCTAssertEqual(DayPhase.current(at: Date(), latitude: nil, longitude: nil, pvKW: 0.006, ratedKW: 6), .night)
        XCTAssertEqual(DayPhase.current(at: Date(), latitude: nil, longitude: nil, pvKW: 0.07, ratedKW: 10), .night)
        XCTAssertEqual(DayPhase.current(at: Date(), latitude: nil, longitude: nil, pvKW: 0.5, ratedKW: 6), .day)
    }

    func testNextSunriseAndApproxLongitude() {
        let r = DayPhase.nextSunrise(after: at("2026-06-21 23:00"), latitude: 51.5, longitude: -0.13, timeZone: tz)
        XCTAssertEqual(r.map { Calendar.current.dateComponents(in: tz, from: $0).day }, 22)
        XCTAssertEqual(DayPhase.approximateLongitude(TimeZone(identifier: "America/Los_Angeles")!, at: at("2026-06-21 12:00")), -120)
    }
}
