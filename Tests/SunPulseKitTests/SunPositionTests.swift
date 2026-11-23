import XCTest
@testable import SunPulseKit

final class SunPositionTests: XCTestCase {
    // Generic Bay Area coordinates.
    let lat = 37.4, lon = -122.0

    func testDayAndNight() {
        // 2026-06-21 20:00 UTC = 13:00 PDT, high sun.
        let noon = Date(timeIntervalSince1970: 1_782_072_000)
        XCTAssertGreaterThan(SunPosition.elevation(at: noon, latitude: lat, longitude: lon), 60)
        XCTAssertTrue(SunPosition.isUp(at: noon, latitude: lat, longitude: lon))
        // 2026-11-23 04:58 UTC = 20:58 PST.
        let evening = Date(timeIntervalSince1970: 1_795_409_880)
        XCTAssertFalse(SunPosition.isUp(at: evening, latitude: lat, longitude: lon))
    }

    func testSunsetEdgeInNovember() {
        // Sunset there on 2026-11-22 is about 16:52 PST (00:52 UTC on the 23rd).
        let before = Date(timeIntervalSince1970: 1_795_395_120 - 1800) // ~16:22
        let after = Date(timeIntervalSince1970: 1_795_395_120 + 1800)  // ~17:22
        XCTAssertTrue(SunPosition.isUp(at: before, latitude: lat, longitude: lon))
        XCTAssertFalse(SunPosition.isUp(at: after, latitude: lat, longitude: lon))
    }
}
