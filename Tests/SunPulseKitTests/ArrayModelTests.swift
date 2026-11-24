import XCTest
@testable import SunPulseKit

final class ArrayModelTests: XCTestCase {
    let lat = 34.05, lon = -118.24
    let tz = TimeZone(identifier: "America/Los_Angeles")!

    func testSunAzimuth() {
        let day = SolarClock.day(for: Date(timeIntervalSince1970: 1_795_377_600), latitude: lat, longitude: lon, timeZone: tz)
        let noon = ArrayModel.sun(at: day.solarNoon, latitude: lat, longitude: lon)
        XCTAssertEqual(noon.azimuth, 180, accuracy: 2)
        XCTAssertEqual(noon.elevation, 90 - lat - 20.2, accuracy: 1.5) // declination ≈ −20.2° on Nov 22
        let morning = ArrayModel.sun(at: day.solarNoon.addingTimeInterval(-3 * 3600), latitude: lat, longitude: lon)
        XCTAssertLessThan(morning.azimuth, 160); XCTAssertGreaterThan(morning.azimuth, 110)
    }

    func testPOAOrientationSignatures() {
        // November, 34° N, 18° tilt: south beats north all day; east leads in the morning, west after noon.
        let day = SolarClock.day(for: Date(timeIntervalSince1970: 1_795_377_600), latitude: lat, longitude: lon, timeZone: tz)
        func poa(_ dt: Double, _ az: Double) -> Double {
            let s = ArrayModel.sun(at: day.solarNoon.addingTimeInterval(dt * 3600), latitude: lat, longitude: lon)
            return ArrayModel.clearSkyPOA(elevation: s.elevation, azimuth: s.azimuth, tilt: 18, planeAzimuth: az)
        }
        XCTAssertGreaterThan(poa(0, 180), poa(0, 0) * 1.8)
        XCTAssertGreaterThan(poa(-3, 90), poa(-3, 270))
        XCTAssertGreaterThan(poa(3, 270), poa(3, 90))
        XCTAssertGreaterThan(poa(3.5, 270), poa(3.5, 180)) // late afternoon: west above south
        XCTAssertEqual(ArrayModel.clearSkyPOA(elevation: -2, azimuth: 200, tilt: 18, planeAzimuth: 180), 0)
    }

    func testHungarian() {
        let m: [[Double]] = [[4, 1, 3], [2, 0, 5], [3, 2, 2]]
        let a = ArrayModel.hungarian(m)
        XCTAssertEqual(a.enumerated().map { m[$0.offset][$0.element] }.reduce(0, +), 5) // 1 + 2 + 2
        XCTAssertEqual(Set(a).count, 3)
    }

    /// Synthetic clear day from the model: 7 S, 12 W, 2 E, 3 N (one shaded W panel), with noise.
    func testAssignmentRecoversOrientations() throws {
        let arrays = [ArrayModel.Array(id: 1, name: "AR-01", azimuth: 180, tilt: 18, count: 4),
                      ArrayModel.Array(id: 2, name: "AR-02", azimuth: 180, tilt: 18, count: 3),
                      ArrayModel.Array(id: 3, name: "AR-03", azimuth: 270, tilt: 18, count: 12),
                      ArrayModel.Array(id: 4, name: "AR-04", azimuth: 90, tilt: 18, count: 2),
                      ArrayModel.Array(id: 5, name: "AR-05", azimuth: 0, tilt: 18, count: 3)]
        let truth: [Double] = Array(repeating: 180, count: 7) + Array(repeating: 270, count: 12) + [90, 90] + [0, 0, 0]
        let day = SolarClock.day(for: Date(timeIntervalSince1970: 1_795_377_600), latitude: lat, longitude: lon, timeZone: tz)
        let times = stride(from: day.sunrise!.timeIntervalSince1970, to: day.sunset!.timeIntervalSince1970, by: 300)
            .map { Date(timeIntervalSince1970: $0) }
        var rng = SystemRandomNumberGenerator()
        var samples: [String: [Date: Double]] = [:]
        for (i, az) in truth.enumerated() {
            let serial = String(format: "E%03d", (i * 7) % 24 + 100) // order unrelated to orientation
            for t in times {
                let s = ArrayModel.sun(at: t, latitude: lat, longitude: lon)
                var kw = ArrayModel.clearSkyPOA(elevation: s.elevation, azimuth: s.azimuth, tilt: 18, planeAzimuth: az) / 1000 * 0.327 * 0.85
                kw *= 1 + Double.random(in: -0.03...0.03, using: &rng)
                if i == 10 { kw *= 0.85 } // lightly shaded west panel
                samples[serial, default: [:]][t] = kw
            }
        }
        let r = try XCTUnwrap(ArrayModel.assign(samples: samples, times: times, arrays: arrays, latitude: lat, longitude: lon))
        XCTAssertGreaterThan(r.clearness, ArrayModel.clearThreshold)
        let azOf: [Int64: Double] = [1: 180, 2: 180, 3: 270, 4: 90, 5: 0]
        for (i, az) in truth.enumerated() {
            let serial = String(format: "E%03d", (i * 7) % 24 + 100)
            let p = try XCTUnwrap(r.panels.first { $0.serial == serial })
            XCTAssertEqual(azOf[p.arrayID ?? 0], az, "panel \(i)")
        }
        XCTAssertEqual(r.panels.filter { $0.arrayID == 1 }.count, 4)
        XCTAssertEqual(r.panels.filter { $0.arrayID == 2 }.count, 3)
        XCTAssertGreaterThanOrEqual(r.panels.filter { $0.confidence == .high }.count, 20)
    }

    /// An array that may face either way: the solver picks the azimuth that fits.
    func testAlternateAzimuthChosenByFit() throws {
        let arrays = [ArrayModel.Array(id: 1, name: "A", azimuth: 180, alternateAzimuth: 90, tilt: 18, count: 3),
                      ArrayModel.Array(id: 2, name: "B", azimuth: 270, tilt: 18, count: 3)]
        let day = SolarClock.day(for: Date(timeIntervalSince1970: 1_795_377_600), latitude: lat, longitude: lon, timeZone: tz)
        let times = stride(from: day.sunrise!.timeIntervalSince1970, to: day.sunset!.timeIntervalSince1970, by: 600)
            .map { Date(timeIntervalSince1970: $0) }
        var samples: [String: [Date: Double]] = [:]
        for (i, az) in [90.0, 90, 90, 270, 270, 270].enumerated() {
            for t in times {
                let s = ArrayModel.sun(at: t, latitude: lat, longitude: lon)
                samples["S\(i)", default: [:]][t] = ArrayModel.clearSkyPOA(elevation: s.elevation, azimuth: s.azimuth, tilt: 18, planeAzimuth: az) / 3000
            }
        }
        let r = try XCTUnwrap(ArrayModel.assign(samples: samples, times: times, arrays: arrays, latitude: lat, longitude: lon))
        let a = try XCTUnwrap(r.arrays.first { $0.id == 1 })
        XCTAssertTrue(a.usedAlternate)
        XCTAssertEqual(a.azimuth, 90)
        XCTAssertLessThan(try XCTUnwrap(a.costAlternate), try XCTUnwrap(a.costPrimary))
    }

    func testGlitchRowsAndCoverage() {
        let rise = Date(timeIntervalSince1970: 0), set = rise.addingTimeInterval(10 * 3600)
        XCTAssertTrue(ArrayModel.coversDay(first: rise.addingTimeInterval(3600), last: set.addingTimeInterval(-1800), sunrise: rise, sunset: set))
        // Data from 11:09 only (today): not a full day.
        XCTAssertFalse(ArrayModel.coversDay(first: rise.addingTimeInterval(4 * 3600), last: set, sunrise: rise, sunset: set))
        XCTAssertFalse(ArrayModel.coversDay(first: rise, last: set.addingTimeInterval(-3 * 3600), sunrise: rise, sunset: set))
    }
}

final class PanelGatingTests: XCTestCase {
    func testLowJudgementConditions() {
        XCTAssertTrue(PanelAnalysis.lowJudgementAllowed(sunElevation: 35, arrayKW: 4, ratedKW: 7.848))
        XCTAssertFalse(PanelAnalysis.lowJudgementAllowed(sunElevation: 12, arrayKW: 4, ratedKW: 7.848))  // low sun
        XCTAssertFalse(PanelAnalysis.lowJudgementAllowed(sunElevation: 35, arrayKW: 1.0, ratedKW: 7.848)) // < 15 %
        XCTAssertFalse(PanelAnalysis.lowJudgementAllowed(sunElevation: 35, arrayKW: nil, ratedKW: 7.848))
    }

    func testPeerMediansByGroup() {
        let panels: [(serial: String, group: String?, kW: Double)] =
            (1...4).map { ("S\($0)", "f0", 0.25) } + (1...3).map { ("N\($0)", "f3", 0.08) }
            + (1...2).map { ("E\($0)", "f2", 0.05) } + [("U1", nil, 0.2)]
        let m = PanelAnalysis.peerMedians(panels)
        XCTAssertEqual(m["S1"], 0.25)
        XCTAssertEqual(m["N1"], 0.08)          // 3 of the same facing: compared among themselves
        XCTAssertNil(m["E1"])                  // only 2 east: never against the south panels
        XCTAssertNil(m["U1"])                  // no facing: not compared
        XCTAssertFalse(PanelAnalysis.isLow(0.05, median: m["E1"], belowPercent: 40))
        XCTAssertFalse(PanelAnalysis.isLow(0.08, median: m["N2"], belowPercent: 40))
        XCTAssertNil(PanelAnalysis.peerMedians(panels, minGroup: 4)["N1"])
    }

    func testPeerMediansWithoutAnyFacingUseWholeArray() {
        let panels: [(serial: String, group: String?, kW: Double)] = [("A", nil, 0.2), ("B", nil, 0.3), ("C", nil, 0.1)]
        XCTAssertEqual(PanelAnalysis.peerMedians(panels)["C"], 0.2)
    }
}

final class CityCatalogTests: XCTestCase {
    func testBundledListIsLargeAndValid() {
        let all = CityCatalog.all
        XCTAssertGreaterThanOrEqual(all.count, 1000)
        XCTAssertEqual(Set(all.map(\.id)).count, all.count, "duplicate city")
        let zones = Set(TimeZone.knownTimeZoneIdentifiers)
        for c in all {
            XCTAssertNotNil(TimeZone(identifier: c.timeZone), "\(c.nameEN): unknown zone \(c.timeZone)")
            XCTAssertTrue(abs(c.latitude) <= 90 && abs(c.longitude) <= 180, c.nameEN)
            XCTAssertFalse(c.nameZH.isEmpty, c.nameEN)
        }
    }

    func testSearch() {
        XCTAssertEqual(CityCatalog.search("洛杉矶").first?.nameEN, "Los Angeles")
        XCTAssertEqual(CityCatalog.search("pasadena").first?.timeZone, "America/Los_Angeles")
        XCTAssertEqual(CityCatalog.search("zurich").first?.nameEN, "Zurich")
        XCTAssertEqual(CityCatalog.search("Zürich").first?.nameEN, "Zurich")
        XCTAssertEqual(CityCatalog.search("上海").first?.timeZone, "Asia/Shanghai")
        XCTAssertTrue(CityCatalog.search("  ").isEmpty)
        XCTAssertLessThanOrEqual(CityCatalog.search("a", limit: 5).count, 5)
    }

    func testParseOverridesAndNearest() {
        let list = CityCatalog.parse("""
        # comment
        #tz America/Denver US
        Denver|丹佛|39.74|-104.99
        Rapid City|拉皮德城|44.08|-103.23|America/Chicago
        """)
        XCTAssertEqual(list.map(\.timeZone), ["America/Denver", "America/Chicago"])
        XCTAssertEqual(list[0].country, "US")
        XCTAssertEqual(CityCatalog.nearest(latitude: 39.7, longitude: -105.0, in: list)?.nameEN, "Denver")
        XCTAssertNil(CityCatalog.nearest(latitude: 0, longitude: 0, in: list))
    }
}

final class SiteLocationTests: XCTestCase {
    func testResolveAndEstimate() {
        let set = SiteLocation.resolve(latitude: 34.05, longitude: -118.24, timeZone: TimeZone(identifier: "America/Los_Angeles")!)
        XCTAssertFalse(set.estimated)
        XCTAssertEqual(set.latitude, 34.05)
        let est = SiteLocation.resolve(latitude: nil, longitude: nil, timeZone: TimeZone(identifier: "America/Los_Angeles")!)
        XCTAssertTrue(est.estimated)
        XCTAssertEqual(est.longitude, -122, accuracy: 3)
        let other = SiteLocation.approximate(TimeZone(identifier: "Asia/Kathmandu")!)
        XCTAssertTrue(other.estimated)
        XCTAssertTrue(abs(other.longitude) <= 180)
    }
}

final class OrientationSuggestTests: XCTestCase {
    func testClusters() {
        let days = [OrientationSuggest.PanelDay(serial: "E1", amKWh: 0.8, pmKWh: 0.3),
                    OrientationSuggest.PanelDay(serial: "W1", amKWh: 0.3, pmKWh: 0.9),
                    OrientationSuggest.PanelDay(serial: "W2", amKWh: 0.35, pmKWh: 0.95),
                    OrientationSuggest.PanelDay(serial: "S1", amKWh: 0.6, pmKWh: 0.6)]
        let s = OrientationSuggest.suggest(days)
        XCTAssertEqual(s.first?.cluster, .afternoon)
        XCTAssertEqual(s.first?.serials, ["W1", "W2"])
        XCTAssertEqual(s.first { $0.cluster == .morning }?.serials, ["E1"])
        XCTAssertEqual(s.first { $0.cluster == .noon }?.serials, ["S1"])
    }
}
