import XCTest
@testable import SunPulseKit

final class HotSpotsTests: XCTestCase {
    func testComparesWithinFacingOnly() {
        // West panels run hot in the afternoon sun; north ones are cool. Only the west outlier counts.
        let temps = ["w1": 40.0, "w2": 41, "w3": 52, "n1": 28, "n2": 29, "n3": 30]
        let facing: [String: PanelOrientation.Facing] = ["w1": .west, "w2": .west, "w3": .west, "n1": .north, "n2": .north, "n3": .north]
        let r = HotSpots.find(temps: temps, facing: facing, delta: 8)
        XCTAssertEqual(r.hot.keys.sorted(), ["w3"])
        XCTAssertEqual(r.hot["w3"] ?? 0, 11, accuracy: 1e-9)
        XCTAssertTrue(r.unjudged.isEmpty)
    }

    func testTooFewPeersIsNotJudged() {
        let temps = ["e1": 30.0, "e2": 50, "s1": 35, "s2": 36, "s3": 37]
        let facing: [String: PanelOrientation.Facing] = ["e1": .east, "e2": .east, "s1": .south, "s2": .south, "s3": .south]
        let r = HotSpots.find(temps: temps, facing: facing, delta: 8)
        XCTAssertTrue(r.hot.isEmpty)
        XCTAssertEqual(r.unjudged, [.east])
    }
}
