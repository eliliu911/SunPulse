import XCTest
@testable import SunPulseKit

final class RoofLayoutTests: XCTestCase {
    func layout() -> RoofLayout {
        let json = """
        {"origin":[100,100],"pixelsPerMeter":20,"outline":[[0,0],[200,0],[200,200],[0,200]],"ridges":[],
         "eaveHeight":2.8,"ridgeHeight":3.6,"panelBaseHeight":3,"panelLength":1.559,"panelWidth":1.046,"tilt":18,
         "arrays":[{"group":"W","azimuth":270,"slots":[[10,10],[10,40],[10,70]]},
                   {"group":"S","azimuth":180,"slots":[[100,150],[130,150]]},
                   {"group":"N","azimuth":0,"slots":[[100,20]]}],
         "junctionBox":{"at":[5,5],"z":3.1},
         "circuits":[{"name":"1","arrays":["W"],"conduits":[]}]}
        """
        return try! JSONDecoder().decode(RoofLayout.self, from: Data(json.utf8))
    }

    func testWorldCoordinates() {
        let w = layout().world(.init(120, 60))
        XCTAssertEqual(w.x, 1, accuracy: 1e-9)   // east
        XCTAssertEqual(w.y, 2, accuracy: 1e-9)   // north (image y grows down)
    }

    func testFacingFromAzimuth() {
        XCTAssertEqual(PanelOrientation.Facing(azimuth: 180), .south)
        XCTAssertEqual(PanelOrientation.Facing(azimuth: 270), .west)
        XCTAssertEqual(PanelOrientation.Facing(azimuth: 90), .east)
        XCTAssertEqual(PanelOrientation.Facing(azimuth: 0), .north)
        XCTAssertEqual(PanelOrientation.Facing(azimuth: 359), .north)
    }

    func testSeedPlacesMostLikelyFirst() {
        // Three clear west panels, two south, one north; plus a doubtful one that loses the last west slot.
        let seed = PanelOrientationSeed(source: nil, panels: [
            .init(serial: "A", p: [0.03, 0.97, 0, 0], array: nil, slot: nil),
            .init(serial: "B", p: [0.05, 0.95, 0, 0], array: nil, slot: nil),
            .init(serial: "C", p: [0.45, 0.55, 0, 0], array: nil, slot: nil),
            .init(serial: "D", p: [0.04, 0.96, 0, 0], array: nil, slot: nil),
            .init(serial: "E", p: [0.9, 0.1, 0, 0], array: nil, slot: nil),
            .init(serial: "F", p: [0.2, 0, 0, 0.8], array: nil, slot: nil),
        ])
        let placed = Dictionary(uniqueKeysWithValues: seed.placements(layout: layout()).map { ($0.serial, $0) })
        XCTAssertEqual(placed.count, 6)
        XCTAssertEqual(["A", "B", "D"].map { placed[$0]?.array }, ["W", "W", "W"])
        XCTAssertEqual(placed["C"]?.array, "S") // west is full: its second choice
        XCTAssertEqual(placed["E"]?.array, "S")
        XCTAssertEqual(placed["F"]?.array, "N")
        XCTAssertEqual(Set(placed.values.filter { $0.array == "S" }.map(\.slot)), [0, 1])
    }

    func testMoveSwapsWithLeastLikelyUnconfirmed() {
        let rows = [
            PanelOrientation(serial: "A", probabilities: [0.1, 0.9, 0, 0], array: "W", slot: 0),
            PanelOrientation(serial: "B", probabilities: [0.4, 0.6, 0, 0], array: "W", slot: 1),
            PanelOrientation(serial: "C", probabilities: [0.0, 1.0, 0, 0], array: "W", slot: 2, confirmed: true),
            PanelOrientation(serial: "X", probabilities: [0.3, 0.7, 0, 0], array: "S", slot: 0),
        ]
        let moved = PanelOrientation.moving(rows, serial: "X", to: "W", facing: .west)!
        let by = Dictionary(uniqueKeysWithValues: moved.map { ($0.serial, $0) })
        XCTAssertEqual(by["X"]?.array, "W"); XCTAssertEqual(by["X"]?.slot, 1); XCTAssertEqual(by["X"]?.confirmed, true)
        XCTAssertEqual(by["B"]?.array, "S"); XCTAssertEqual(by["B"]?.slot, 0); XCTAssertEqual(by["B"]?.confirmed, false)
        XCTAssertEqual(by["C"]?.slot, 2) // confirmed panels never move
        XCTAssertNil(PanelOrientation.moving(rows, serial: "A", to: "W", facing: .west)) // already there
    }

    func testLayoutRoundTripsWithPointArrays() throws {
        let data = try JSONEncoder().encode(layout())
        XCTAssertTrue(String(decoding: data, as: UTF8.self).contains("[100,100]"))
        XCTAssertEqual(try JSONDecoder().decode(RoofLayout.self, from: data), layout())
    }

    func testNewerSeedKeepsConfirmedStringMembership() {
        var old = layout(); old.circuits = [.init(name: "1", arrays: ["W"], conduits: [], panels: ["A", "B"], inferred: false)]
        var new = layout(); new.version = 2
        let merged = new.replacing(old)
        XCTAssertEqual(merged.version, 2)
        XCTAssertEqual(merged.circuits?.first?.panels, ["A", "B"])
    }
}
