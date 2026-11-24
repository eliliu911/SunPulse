import XCTest
@testable import SunPulseKit

/// Shapes taken from a real PV-only PVS6 probe (fw 2025.10.20): livedata net/load are "nan",
/// meters are per-field, no inverters at night.
final class DerivationTests: XCTestCase {
    private func meterVars(consumptionKW: String = "1.362024", productionKW: String = "0.002413",
                           imported: String = "10000.0", exported: String = "11000.0",
                           pvLifetime: String = "12345.67") -> [String: Any] {
        [
            "/sys/devices/meter/0/sn": "PVS6M00000001c", "/sys/devices/meter/0/prodMdlNm": "PVS6M0400c",
            "/sys/devices/meter/0/p3phsumKw": consumptionKW,
            "/sys/devices/meter/0/posLtea3phsumKwh": imported, "/sys/devices/meter/0/negLtea3phsumKwh": exported,
            "/sys/devices/meter/0/netLtea3phsumKwh": "-1000.0",
            "/sys/devices/meter/1/sn": "PVS6M00000001p", "/sys/devices/meter/1/prodMdlNm": "PVS6M0400p",
            "/sys/devices/meter/1/p3phsumKw": productionKW,
            "/sys/devices/meter/1/posLtea3phsumKwh": "0.000000", "/sys/devices/meter/1/negLtea3phsumKwh": "0.000000",
            "/sys/devices/meter/1/netLtea3phsumKwh": pvLifetime,
        ]
    }

    private let pvOnlyLive: [String: Any] = [
        "/sys/livedata/pv_p": "0.000000", "/sys/livedata/pv_en": "12345.67",
        "/sys/livedata/net_p": "nan", "/sys/livedata/site_load_p": "nan", "/sys/livedata/time": "1795390157",
    ]

    func testPVOnlySiteUsesConsumptionMeterForGrid() throws {
        let live = VarserverParser.liveData(from: pvOnlyLive)
        let meters = VarserverParser.meters(from: meterVars())
        let now = Date(timeIntervalSince1970: 1_795_405_000) // local receive time, not the device clock
        let p = try XCTUnwrap(Derivation.power(live: live, meters: meters, at: now))
        XCTAssertEqual(p.time, now)
        XCTAssertEqual(p.pvKW, 0)
        XCTAssertEqual(p.pvSource, .livedata)
        XCTAssertEqual(try XCTUnwrap(p.gridKW), 1.362024, accuracy: 1e-9)
        XCTAssertEqual(p.gridSource, .meter)
        // Load from the same meter snapshot: production 0.002413 + net 1.362024.
        XCTAssertEqual(try XCTUnwrap(p.loadKW), 1.364437, accuracy: 1e-9)
    }

    func testLivedataPreferredWhenFinite() throws {
        let live = VarserverParser.liveData(from: ["/sys/livedata/pv_p": "3.0", "/sys/livedata/net_p": "-1.0",
                                                   "/sys/livedata/site_load_p": "2.1"])
        let p = try XCTUnwrap(Derivation.power(live: live, meters: VarserverParser.meters(from: meterVars())))
        XCTAssertEqual(p.gridKW, -1.0)
        XCTAssertEqual(p.gridSource, .livedata)
        XCTAssertEqual(p.loadKW, 2.1)
    }

    func testFallsBackToMetersWithoutLivedata() throws {
        let meters = VarserverParser.meters(from: meterVars(consumptionKW: "-2.5", productionKW: "4.0"))
        let p = try XCTUnwrap(Derivation.power(live: nil, meters: meters))
        XCTAssertEqual(p.pvKW, 4.0)
        XCTAssertEqual(p.pvSource, .meter)
        XCTAssertEqual(p.gridKW, -2.5)
        XCTAssertEqual(try XCTUnwrap(p.loadKW), 1.5, accuracy: 1e-9)
        XCTAssertNil(Derivation.power(live: nil, meters: []))
    }

    func testNegativeNightProductionIsClamped() throws {
        let meters = VarserverParser.meters(from: meterVars(productionKW: "-0.004"))
        XCTAssertEqual(try XCTUnwrap(Derivation.power(live: nil, meters: meters)).pvKW, 0)
    }

    func testCountersFromLiveAndMeters() {
        let c = Derivation.counters(live: VarserverParser.liveData(from: pvOnlyLive),
                                    meters: VarserverParser.meters(from: meterVars()))
        XCTAssertEqual(c.pvKWh, 12345.67)
        XCTAssertEqual(c.importedKWh, 10000.0)
        XCTAssertEqual(c.exportedKWh, 11000.0)
        // Without livedata, PV comes from the production meter's lifetime counter.
        XCTAssertEqual(Derivation.counters(live: nil, meters: VarserverParser.meters(from: meterVars())).pvKWh,
                       12345.67)
    }

    func testDeltaHandlesNoiseResetAndMissing() {
        XCTAssertEqual(Derivation.delta(from: 100, to: 101.5), 1.5)
        XCTAssertEqual(Derivation.delta(from: 100, to: 99.99), 0)       // float noise
        XCTAssertEqual(Derivation.delta(from: 12345, to: 0.4), 0.4)     // counter reset
        XCTAssertEqual(Derivation.delta(from: nil, to: 5), 0)
        XCTAssertEqual(Derivation.delta(from: 5, to: .nan), 0)
    }

    func testQuarterHourAndDailyBuckets() throws {
        let t0 = Date(timeIntervalSince1970: 1_795_392_000) // 2026-11-23 00:00:00 UTC
        func s(_ dt: TimeInterval, pv: Double, imp: Double, exp: Double) -> EnergyCounters {
            EnergyCounters(time: t0.addingTimeInterval(dt), pvKWh: pv, importedKWh: imp, exportedKWh: exp)
        }
        let samples = [s(0, pv: 10, imp: 100, exp: 50),
                       s(600, pv: 10.5, imp: 100.2, exp: 50.4),
                       s(1200, pv: 11, imp: 100.3, exp: 50.9),   // next quarter hour
                       s(1500, pv: 0.25, imp: 100.4, exp: 51.0)] // PV counter reset
        let q = Derivation.buckets(samples, bucketStart: Derivation.quarterHourStart)
        let first = try XCTUnwrap(q[t0])
        XCTAssertEqual(first.pvKWh, 0.5, accuracy: 1e-9)
        XCTAssertEqual(first.importedKWh, 0.2, accuracy: 1e-9)
        XCTAssertEqual(first.exportedKWh, 0.4, accuracy: 1e-9)
        XCTAssertEqual(first.loadKWh, 0.3, accuracy: 1e-9)
        let second = try XCTUnwrap(q[t0.addingTimeInterval(900)])
        XCTAssertEqual(second.pvKWh, 0.75, accuracy: 1e-9)

        let la = try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles"))
        let days = Derivation.buckets(samples) { Derivation.periodStart($0, .day, timeZone: la) }
        XCTAssertEqual(days.count, 1) // 00:00–00:25 UTC is still Nov 22 in Los Angeles
        let dayStart = try XCTUnwrap(days.keys.first)
        XCTAssertEqual(dayStart, Date(timeIntervalSince1970: 1_795_334_400)) // 2026-11-22 00:00 PST
        XCTAssertEqual(try XCTUnwrap(days[dayStart]).pvKWh, 1.25, accuracy: 1e-9)
    }
}
