import XCTest
@testable import SunPulseKit

final class PanelAnalysisTests: XCTestCase {
    func testMedian() {
        XCTAssertNil(PanelAnalysis.median([]))
        XCTAssertEqual(PanelAnalysis.median([3, 1, 2]), 2)
        XCTAssertEqual(PanelAnalysis.median([4, 1, 3, 2]), 2.5)
        XCTAssertEqual(PanelAnalysis.median([0.2]), 0.2)
    }

    func testStandardDeviation() throws {
        XCTAssertEqual(try XCTUnwrap(PanelAnalysis.standardDeviation([2, 4, 4, 4, 5, 5, 7, 9])), 2, accuracy: 1e-9)
    }

    func testLowJudgement() {
        // 40 % below the median is the default threshold.
        XCTAssertTrue(PanelAnalysis.isLow(0.14, median: 0.25, belowPercent: 40))   // −44 %
        XCTAssertFalse(PanelAnalysis.isLow(0.16, median: 0.25, belowPercent: 40))  // −36 %
        XCTAssertFalse(PanelAnalysis.isLow(0.30, median: 0.25, belowPercent: 40))
        // Night: no judgement when the array median is near zero.
        XCTAssertFalse(PanelAnalysis.isLow(0, median: 0.001, belowPercent: 40))
        XCTAssertFalse(PanelAnalysis.isLow(0, median: nil, belowPercent: 40))
    }

    func testRelativeToMedian() throws {
        XCTAssertEqual(try XCTUnwrap(PanelAnalysis.relativeToMedian(0.2, median: 0.25)), -0.2, accuracy: 1e-9)
        XCTAssertNil(PanelAnalysis.relativeToMedian(0.2, median: 0.0))
    }

    func testLabelsFollowSerialOrder() {
        XCTAssertEqual(PanelAnalysis.label(index: 0), "P01")
        XCTAssertEqual(PanelAnalysis.labels(serials: ["E3", "E1", "E2"]), ["E1": "P01", "E2": "P02", "E3": "P03"])
    }

    func testStateSleepingAtNightOfflineOnlyAfterDaytimeWindow() {
        let now = Date(timeIntervalSince1970: 1_795_380_000)
        let old = now.addingTimeInterval(-5 * 3600)
        func st(_ last: Date?, kW: Double = 0, pv: Double?, since: Date?) -> PanelState {
            PanelAnalysis.state(lastReport: last, kW: kW, now: now, sitePVKW: pv, ratedKW: 6, daytimeSince: since,
                                median: 0.25, lowPercent: 40)
        }
        // Night (site PV ≤ 5 % of 6 kW): not reporting is normal.
        XCTAssertEqual(st(old, pv: 0.0, since: nil), .sleeping)
        XCTAssertEqual(st(old, pv: 0.29, since: nil), .sleeping)
        XCTAssertEqual(st(nil, pv: nil, since: nil), .sleeping)
        // Daytime, but for less than 30 minutes: still waking up.
        XCTAssertEqual(st(old, pv: 2, since: now.addingTimeInterval(-600)), .sleeping)
        // Daytime for 30+ minutes and no report for 30+ minutes: offline.
        XCTAssertEqual(st(old, pv: 2, since: now.addingTimeInterval(-1800)), .offline)
        XCTAssertEqual(st(now.addingTimeInterval(-1700), kW: 0.25, pv: 2, since: now.addingTimeInterval(-7200)), .producing)
        XCTAssertEqual(st(now.addingTimeInterval(-60), kW: 0.1, pv: 2, since: now.addingTimeInterval(-7200)), .low)
        XCTAssertTrue(PanelAnalysis.isDaytime(sitePVKW: 0.31, ratedKW: 6))
        XCTAssertFalse(PanelAnalysis.isDaytime(sitePVKW: 0.3, ratedKW: 6))
        // Sun down at the configured location: sleeping even if the meter reads daytime power.
        XCTAssertEqual(PanelAnalysis.state(lastReport: old, kW: 0, now: now, sitePVKW: 2, ratedKW: 6,
                                           daytimeSince: now.addingTimeInterval(-7200), median: 0.25, lowPercent: 40,
                                           sunUp: false), .sleeping)
        XCTAssertEqual(PanelAnalysis.state(lastReport: old, kW: 0, now: now, sitePVKW: 2, ratedKW: 6,
                                           daytimeSince: now.addingTimeInterval(-7200), median: 0.25, lowPercent: 40,
                                           sunUp: true), .offline)
    }
}
