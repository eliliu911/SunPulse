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

    func testEquipmentNoteLanguage() throws {
        let note = ["zh-Hans": ["60A 无熔断"], "en": ["60 A non-fused"]]
        XCTAssertEqual(RoofLayout.noteLines(note, language: "zh-Hans"), ["60A 无熔断"])
        XCTAssertEqual(RoofLayout.noteLines(note, language: "zh-Hant-TW"), ["60A 无熔断"])
        XCTAssertEqual(RoofLayout.noteLines(note, language: "de"), ["60 A non-fused"])
        XCTAssertEqual(RoofLayout.noteLines(nil, language: "en"), [])
        let json = #"{"kind":"acDisconnect","at":[1,2],"zLow":1,"zHigh":1.5,"note":{"en":["60 A"]}}"#
        XCTAssertEqual(try JSONDecoder().decode(RoofLayout.Equipment.self, from: Data(json.utf8)).note?["en"], ["60 A"])
    }

    func testEquipmentConduitFromRoofIsOptional() throws {
        let plain = #"{"kind":"pvs6","at":[1,2],"zLow":1,"zHigh":1.5}"#
        XCTAssertNil(try JSONDecoder().decode(RoofLayout.Equipment.self, from: Data(plain.utf8)).conduitFromRoof)
        let drop = #"{"kind":"acDisconnect","at":[1,2],"zLow":1,"zHigh":1.5,"conduitFromRoof":true}"#
        let e = try JSONDecoder().decode(RoofLayout.Equipment.self, from: Data(drop.utf8))
        XCTAssertEqual(e.conduitFromRoof, true)
        XCTAssertEqual(try JSONDecoder().decode(RoofLayout.Equipment.self, from: JSONEncoder().encode(e)), e)
    }

    func testMoveConfirmsFacingNotSlot() throws {
        var r = rows(); r[3].slotConfirmed = true
        let out = try XCTUnwrap(PanelOrientation.moving(r, serial: "D", to: "W", facing: .west))
        let d = out.first { $0.serial == "D" }!
        XCTAssertTrue(d.confirmed); XCTAssertFalse(d.slotConfirmed)
        XCTAssertTrue(out.allSatisfy { !$0.slotConfirmed })
    }

    func testOrientationDecodesWithoutSlotFlag() throws {
        let json = #"{"serial":"A","probabilities":[1,0,0,0],"array":"S","slot":0,"confirmed":true}"#
        let o = try JSONDecoder().decode(PanelOrientation.self, from: Data(json.utf8))
        XCTAssertTrue(o.confirmed); XCTAssertFalse(o.slotConfirmed)
    }

    // MARK: User-confirmed corrections

    func rows() -> [PanelOrientation] {
        [PanelOrientation(serial: "A", probabilities: [0.5, 0.5, 0, 0], array: "W", slot: 0),
         PanelOrientation(serial: "B", probabilities: [0.4, 0.6, 0, 0], array: "W", slot: 1),
         PanelOrientation(serial: "C", probabilities: [0.1, 0.9, 0, 0], array: "W", slot: 2),
         PanelOrientation(serial: "D", probabilities: [0.5, 0.3, 0, 0.2], array: "S", slot: 0),
         PanelOrientation(serial: "E", probabilities: [0.5, 0.3, 0, 0.2], array: "S", slot: 1)]
    }

    func swap() -> PanelCorrections.Correction {
        .init(id: "swap", source: "用户确认", panels: [
            .init(serial: "D", array: "W", slot: 0), .init(serial: "E", array: "W", slot: 1),
            .init(serial: "A", array: "S", slot: 0, p: [0.98, 0, 0, 0.02]), .init(serial: "B", array: "S", slot: 1)])
    }

    func testCorrectionSwapsAndConfirmsBySerial() throws {
        let out = try swap().applied(to: rows(), layout: layout()).get()
        let by = Dictionary(uniqueKeysWithValues: out.map { ($0.serial, $0) })
        XCTAssertEqual([by["A"]!.array, by["B"]!.array, by["D"]!.array, by["E"]!.array], ["S", "S", "W", "W"])
        XCTAssertEqual([by["A"]!.slot, by["B"]!.slot, by["D"]!.slot, by["E"]!.slot], [0, 1, 0, 1])
        XCTAssertTrue(["A", "B", "D", "E"].allSatisfy { by[$0]!.confirmed && by[$0]!.slotConfirmed })
        XCTAssertFalse(by["C"]!.slotConfirmed)
        XCTAssertEqual(by["C"], rows()[2]) // others untouched
        XCTAssertEqual(by["A"]!.probabilities, [0.98, 0, 0, 0.02])
        XCTAssertEqual(by["B"]!.probabilities, [0.4, 0.6, 0, 0]) // kept when the file gives none
        // Idempotent: applying again gives the same rows.
        XCTAssertEqual(try swap().applied(to: out, layout: layout()).get(), out)
    }

    /// The user confirms the array but not the slot: the slot stays a placeholder with its basis.
    func testCorrectionConfirmsArrayOnly() throws {
        let c = PanelCorrections.Correction(id: "order", source: "用户确认", panels: [
            .init(serial: "A", array: "W", slot: 2, slotConfirmed: false, slotBasis: PanelOrientation.SlotBasis.shading),
            .init(serial: "C", array: "W", slot: 0, slotConfirmed: false, slotBasis: PanelOrientation.SlotBasis.shading),
            .init(serial: "D", array: "S", slot: 0, slotConfirmed: false)])
        let out = try c.applied(to: rows(), layout: layout()).get()
        let by = Dictionary(uniqueKeysWithValues: out.map { ($0.serial, $0) })
        XCTAssertEqual([by["A"]!.slot, by["C"]!.slot], [2, 0])
        XCTAssertTrue(["A", "C", "D"].allSatisfy { by[$0]!.confirmed && by[$0]!.arrayIsConfirmed && !by[$0]!.slotConfirmed })
        XCTAssertEqual(by["A"]!.slotBasis, "shading")
        XCTAssertNil(by["D"]!.slotBasis)
        XCTAssertFalse(by["B"]!.arrayIsConfirmed)
        // Moving a panel by hand afterwards drops the basis; the moved panel's array is the user's word.
        let moved = try XCTUnwrap(PanelOrientation.moving(out.map { var o = $0; if o.serial == "B" { o.confirmed = false }; return o },
                                                          serial: "E", to: "W", facing: .west))
        let m = Dictionary(uniqueKeysWithValues: moved.map { ($0.serial, $0) })
        XCTAssertTrue(m["E"]!.arrayConfirmed); XCTAssertNil(m["E"]!.slotBasis)
        XCTAssertFalse(m["B"]!.arrayConfirmed)
    }

    func testOrientationDecodesWithoutNewFields() throws {
        let json = #"{"serial":"X","probabilities":[1,0,0,0],"array":"S","slot":0,"confirmed":true,"slotConfirmed":true}"#
        let o = try JSONDecoder().decode(PanelOrientation.self, from: Data(json.utf8))
        XCTAssertFalse(o.arrayConfirmed); XCTAssertNil(o.slotBasis); XCTAssertTrue(o.arrayIsConfirmed)
        let m = try JSONDecoder().decode(PanelCorrections.Move.self, from: Data(#"{"serial":"X","array":"S","slot":0}"#.utf8))
        XCTAssertNil(m.slotConfirmed) // = exact slot, as before
    }

    func testCorrectionRefusesUnsafeMoves() {
        var c = swap(); c.panels.removeLast() // B stays on W#1, which E would also take
        XCTAssertEqual(c.applied(to: rows(), layout: layout()), .failure(.slotTaken("W", 1)))
        c = swap(); c.panels[0].serial = "Z"
        XCTAssertEqual(c.applied(to: rows(), layout: layout()), .failure(.unknownSerial("Z")))
        c = swap(); c.panels[0].slot = 9
        XCTAssertEqual(c.applied(to: rows(), layout: layout()), .failure(.unknownSlot("W", 9)))
        c = swap(); c.panels[1].serial = "D"
        XCTAssertEqual(c.applied(to: rows(), layout: layout()), .failure(.duplicate("D")))
        XCTAssertEqual(PanelCorrections.Correction.Problem.unknownSerial("ABCDEF123456").summary, "unknown panel …3456")
    }

    /// Hot spots follow the corrected facing: a south panel that sat in the west array is no longer
    /// compared with the cooler west panels.
    func testHotSpotsUseCorrectedFacing() throws {
        let temps: [String: Double] = ["A": 45, "B": 45, "C": 30, "D": 30, "E": 30, "F": 30, "H": 30, "G": 45, "J": 45]
        func facings(_ rows: [PanelOrientation]) -> [String: PanelOrientation.Facing] {
            var f = Dictionary(uniqueKeysWithValues: rows.map { r in
                (r.serial, PanelOrientation.Facing(azimuth: layout().arrays.first { $0.group == r.array }!.azimuth)!) })
            f["F"] = .west; f["H"] = .west; f["G"] = .south; f["J"] = .south
            return f
        }
        let before = HotSpots.find(temps: temps, facing: facings(rows()), delta: 8)
        XCTAssertEqual(Set(before.hot.keys), ["A", "B"]) // south panels among the west ones
        let after = HotSpots.find(temps: temps, facing: facings(try swap().applied(to: rows(), layout: layout()).get()), delta: 8)
        XCTAssertTrue(after.hot.isEmpty)
    }

    func testCorrectionsFileDecodes() throws {
        let json = #"{"corrections":[{"id":"x","source":"用户确认 2026-11-24","panels":[{"serial":"A","array":"S","slot":0}]}]}"#
        let f = try JSONDecoder().decode(PanelCorrections.self, from: Data(json.utf8))
        XCTAssertEqual(f.corrections[0].panels, [.init(serial: "A", array: "S", slot: 0)])
    }

    func testSettingSlotConfirmed() {
        let layout = RoofLayout(origin: .init(0, 0), pixelsPerMeter: 20, outline: [], ridges: [], eaveHeight: 2.8, ridgeHeight: 3.6,
                                panelBaseHeight: 3, panelLength: 1.6, panelWidth: 1, tilt: 18,
                                arrays: [.init(group: "AR-03", azimuth: 270, slots: [.init(1, 1)])])
        let o = PanelOrientation(serial: "A", probabilities: [0, 1, 0, 0], array: "AR-03", slot: 0, slotBasis: "shading")
        let c = o.settingSlotConfirmed(true, layout: layout)
        XCTAssertEqual(c?.slotConfirmed, true)
        XCTAssertEqual(c?.confirmed, true)
        XCTAssertEqual(c?.arrayConfirmed, true)
        XCTAssertEqual(c?.slot, 0)
        XCTAssertNil(c?.settingSlotConfirmed(true, layout: layout))       // already confirmed
        XCTAssertNil(o.settingSlotConfirmed(false, layout: layout))       // nothing to undo
        XCTAssertNil(o.settingSlotConfirmed(true, layout: nil))           // no layout
        var off = o; off.slot = 3
        XCTAssertNil(off.settingSlotConfirmed(true, layout: layout))      // slot not in the layout
        var none = o; none.array = ""
        XCTAssertNil(none.settingSlotConfirmed(true, layout: layout))     // no array
        let undone = c?.settingSlotConfirmed(false, layout: layout)
        XCTAssertEqual(undone?.slotConfirmed, false)
        XCTAssertEqual(undone?.arrayIsConfirmed, true)
        XCTAssertEqual(undone?.slotBasis, "shading")
    }
}
