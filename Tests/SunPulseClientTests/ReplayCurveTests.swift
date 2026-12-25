import XCTest
@testable import SunPulseClient

final class ReplayCurveTests: XCTestCase {
    func testLastKnownReport() {
        let pts = [APIInverterPoint(ts: 1000, kW: 0.1), APIInverterPoint(ts: 1300, kW: 0.3), APIInverterPoint(ts: 5000, kW: 0.2)]
        func at(_ t: Double) -> (ts: Int64, kW: Double)? { ReplayCurve.known(pts, at: Date(timeIntervalSince1970: t)) }
        XCTAssertNil(at(999))
        XCTAssertEqual(at(1150)?.kW ?? 0, 0.2, accuracy: 1e-9)
        XCTAssertEqual(at(1150)?.ts, 1000)
        XCTAssertEqual(at(2500)?.kW, 0.3) // held in a silence, with the time it was reported
        XCTAssertEqual(at(2500)?.ts, 1300)
        XCTAssertEqual(at(9000)?.ts, 5000)
    }

    func p(_ ts: Int64, _ kW: Double, _ c: Double? = nil) -> APIInverterPoint { APIInverterPoint(ts: ts, kW: kW, heatsinkC: c) }
    func at(_ ts: Int64) -> Date { Date(timeIntervalSince1970: TimeInterval(ts)) }

    func testInterpolateBetweenPointsAndInGaps() {
        let pts = [p(1000, 0.1), p(1300, 0.3), p(3000, 0.2)] // 1300 → 3000 is a gap (> 15 min)
        XCTAssertEqual(ReplayCurve.interpolate(pts, at: at(1150)), 0.2, accuracy: 1e-9)
        XCTAssertEqual(ReplayCurve.interpolate(pts, at: at(2000)), 0)  // in the gap
        XCTAssertEqual(ReplayCurve.interpolate(pts, at: at(3100)), 0)  // after the last point
        XCTAssertEqual(ReplayCurve.interpolate(pts, at: at(700)), 0.1) // < 10 min before the first
        XCTAssertEqual(ReplayCurve.interpolate(pts, at: at(100)), 0)
        XCTAssertEqual(ReplayCurve.interpolate([], at: at(100)), 0)
    }

    func testIntegrateSkipsGaps() {
        let pts = [p(0, 0.36), p(600, 0.36), p(5000, 0.36), p(5600, 0.36)]
        // 0.36 kW for 600 s = 0.06 kWh; the 600 → 5000 gap adds nothing.
        XCTAssertEqual(ReplayCurve.integrate(pts, until: at(600)), 0.06, accuracy: 1e-9)
        XCTAssertEqual(ReplayCurve.integrate(pts, until: at(300)), 0.03, accuracy: 1e-9)
        XCTAssertEqual(ReplayCurve.integrate(pts, until: at(4000)), 0.06, accuracy: 1e-9)
        XCTAssertEqual(ReplayCurve.integrate(pts, until: at(9999)), 0.12, accuracy: 1e-9)
        XCTAssertEqual(ReplayCurve.integrate([p(0, 1)], until: at(100)), 0)
    }

    func testNearestTemperatureWithin15Minutes() {
        let pts = [p(0, 0, 30), p(600, 0, nil), p(1200, 0, 40)]
        XCTAssertEqual(ReplayCurve.nearestTemp(pts, at: at(700)), 40)
        XCTAssertEqual(ReplayCurve.nearestTemp(pts, at: at(200)), 30)
        XCTAssertNil(ReplayCurve.nearestTemp(pts, at: at(3000)))
    }
}
