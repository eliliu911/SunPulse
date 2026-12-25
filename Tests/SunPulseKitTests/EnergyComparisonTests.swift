import XCTest
@testable import SunPulseKit

final class EnergyComparisonTests: XCTestCase {
    let day = Date(timeIntervalSince1970: 1_795_334_400) // 2026-11-22 00:00 PST
    func at(_ h: Double) -> Date { day.addingTimeInterval(h * 3600) }
    func slot(_ h: Double, _ kWh: Double) -> EnergyComparison.Slot { (Int64(at(h).timeIntervalSince1970), EnergyTotals(pvKWh: kWh, importedKWh: 0.1)) }
    func gap(_ a: Double, _ b: Double, _ kWh: Double) -> EnergyComparison.Gap {
        (Int64(at(a).timeIntervalSince1970), Int64(at(b).timeIntervalSince1970), EnergyTotals(pvKWh: kWh))
    }
    func pv(to h: Double, _ slots: [EnergyComparison.Slot], _ gaps: [EnergyComparison.Gap] = [], from: Double = 0, records: Double? = 0, until: Double = 48) -> Double? {
        EnergyComparison.energy(from: at(from), to: at(h), slots: slots, gaps: gaps, recordedFrom: records.map(at), recordedUntil: at(until))?.pvKWh
    }

    func testTheSlotCutByTheMomentCountsByItsShare() {
        let slots = [slot(9.75, 0.6), slot(10, 0.9), slot(10.25, 0.9)]
        XCTAssertEqual(pv(to: 10, slots) ?? -1, 0.6, accuracy: 1e-9)
        XCTAssertEqual(pv(to: 10 + 5 / 60, slots) ?? -1, 0.9, accuracy: 1e-9) // a third of the 10:00 slot, not all of it
        XCTAssertEqual(pv(to: 11, slots) ?? -1, 2.4, accuracy: 1e-9)
        // The slot still running holds energy only up to the last sample: all of it is before 10:20.
        XCTAssertEqual(pv(to: 10 + 20 / 60, slots, until: 10 + 20 / 60) ?? -1, 2.4, accuracy: 1e-9)
    }

    func testOutages() {
        let slots = [slot(8, 0.2), slot(12, 1)]
        // Over: its energy counts.
        XCTAssertEqual(pv(to: 13, slots, [gap(8.25, 12, 6.8)]) ?? -1, 8, accuracy: 1e-9)
        // Still running at the moment: how much of it was made by then is not known.
        XCTAssertNil(pv(to: 11, slots, [gap(8.25, 12, 6.8)]))
        // Across midnight with next to no solar energy: no obstacle. With solar energy: not comparable.
        XCTAssertEqual(pv(to: 13, slots, [gap(-8, 1, 0.01)]) ?? -1, 1.2, accuracy: 1e-9)
        XCTAssertNil(pv(to: 13, slots, [gap(-8, 8, 5)]))
        // In a long period a short outage at its edge is a rounding error.
        XCTAssertNotNil(pv(to: 40, slots + [slot(30, 60)], [gap(39.9, 41, 1)]))
    }

    func testRecordsMustReachBack() {
        XCTAssertNil(pv(to: 13, [slot(12, 1)], records: 11))   // SunPulse was installed at 11:00
        XCTAssertNil(pv(to: 13, [slot(12, 1)], records: nil))
        XCTAssertNotNil(pv(to: 13, [slot(12, 1)], records: 0.2))
        XCTAssertNotNil(pv(to: 13, [slot(12, 1)], [gap(-2, 1, 0)], records: 1)) // began in an outage instead
        XCTAssertNil(pv(to: 0, [slot(12, 1)]))
    }

    func testChange() {
        XCTAssertEqual(EnergyComparison.change(12, from: 10) ?? 0, 0.2, accuracy: 1e-9)
        XCTAssertNil(EnergyComparison.change(12, from: 0.05))
    }
}
