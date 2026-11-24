import XCTest
import SunPulseKit
@testable import SunPulseStore

final class RoofStoreTests: XCTestCase {
    func testLayoutAndOrientationsRoundTrip() throws {
        let db = try SunPulseDatabase.inMemory()
        XCTAssertNil(try db.roofLayout())
        let layout = RoofLayout(origin: .init(0, 0), pixelsPerMeter: 20, outline: [.init(0, 0), .init(10, 0), .init(10, 10)], ridges: [],
                                eaveHeight: 2.8, ridgeHeight: 3.6, panelBaseHeight: 3, panelLength: 1.6, panelWidth: 1, tilt: 18,
                                arrays: [.init(group: "AR-01", azimuth: 180, slots: [.init(1, 1)])])
        try db.setRoofLayout(layout)
        XCTAssertEqual(try db.roofLayout(), layout)

        try db.setPanelOrientations([PanelOrientation(serial: "B", probabilities: [0.7, 0.3, 0, 0], array: "AR-01", slot: 0),
                                     PanelOrientation(serial: "A", probabilities: [0.1, 0.9], array: "AR-03", slot: 2)], source: "seed")
        var rows = try db.panelOrientations()
        XCTAssertEqual(rows.map(\.serial), ["A", "B"])
        XCTAssertEqual(rows[0].probabilities, [0.1, 0.9, 0, 0]) // padded to four
        rows[1].confirmed = true
        try db.setPanelOrientations(rows) // upsert keeps the source
        XCTAssertEqual(try db.panelOrientations()[1].confirmed, true)
        XCTAssertEqual(try db.panelOrientations().count, 2)
    }
}
