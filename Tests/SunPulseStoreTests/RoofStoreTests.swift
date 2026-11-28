import XCTest
import GRDB
import SunPulseKit
@testable import SunPulseStore

final class RoofStoreTests: XCTestCase {
    /// 0.11.20: "AR-1" is not a prefix match for "AR-10".
    func testGroupNameMatchesArrayOnWordBoundary() {
        XCTAssertTrue(SunPulseDatabase.groupNamed("AR-01 南", array: "AR-01"))
        XCTAssertTrue(SunPulseDatabase.groupNamed("AR-01", array: "AR-01"))
        XCTAssertFalse(SunPulseDatabase.groupNamed("AR-10 西", array: "AR-1"))
        XCTAssertFalse(SunPulseDatabase.groupNamed("AR-01", array: ""))
    }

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
        XCTAssertEqual(try db.panelOrientations()[1].slotConfirmed, false) // facing only
        rows[1].slotConfirmed = true
        try db.setPanelOrientations(rows)
        XCTAssertEqual(try db.panelOrientations()[1].slotConfirmed, true)
        XCTAssertEqual(try db.panelOrientations().count, 2)
    }

    func testCorrectionAppliesOnceInOneTransaction() throws {
        let db = try SunPulseDatabase.inMemory()
        let layout = RoofLayout(origin: .init(0, 0), pixelsPerMeter: 20, outline: [], ridges: [], eaveHeight: 2.8, ridgeHeight: 3.6,
                                panelBaseHeight: 3, panelLength: 1.6, panelWidth: 1, tilt: 18,
                                arrays: [.init(group: "AR-01", azimuth: 180, slots: [.init(1, 1)]),
                                         .init(group: "AR-03", azimuth: 270, slots: [.init(5, 5)])])
        try db.setRoofLayout(layout)
        let south = try db.addPanelGroup(name: "AR-01 南", orientation: "S"), west = try db.addPanelGroup(name: "AR-03 西", orientation: "W")
        try db.writer.write { d in
            for s in ["SA", "WB"] { try SunPulseDatabase.touchDevice(d, serial: s, type: "inverter", kind: nil, model: nil, ts: 1) }
        }
        try db.setPanelOrientations([PanelOrientation(serial: "SA", probabilities: [0.5, 0.5, 0, 0], array: "AR-03", slot: 0),
                                     PanelOrientation(serial: "WB", probabilities: [0.5, 0.5, 0, 0], array: "AR-01", slot: 0)],
                                    source: "analysis")
        let c = PanelCorrections.Correction(id: "t", source: "用户确认 2026-11-24", panels: [
            .init(serial: "SA", array: "AR-01", slot: 0, p: [0.98, 0, 0, 0.02]), .init(serial: "WB", array: "AR-03", slot: 0)])
        XCTAssertEqual(try db.applyPanelCorrection(c, layout: layout), .applied)
        let rows = try db.panelOrientations()
        XCTAssertEqual(rows.map(\.array), ["AR-01", "AR-03"])
        XCTAssertTrue(rows.allSatisfy(\.confirmed))
        XCTAssertTrue(rows.allSatisfy(\.slotConfirmed))
        XCTAssertEqual(rows[0].probabilities, [0.98, 0, 0, 0.02])
        let sources = try db.writer.read { try String.fetchAll($0, sql: "SELECT source FROM panel_orientation ORDER BY serial") }
        XCTAssertEqual(sources, ["用户确认 2026-11-24", "用户确认 2026-11-24"])
        XCTAssertEqual(try db.settings()["roof.correction.t"], "用户确认 2026-11-24")
        let roof = try db.writer.read { try String.fetchAll($0, sql: "SELECT roof FROM device ORDER BY serial") }
        XCTAssertEqual(roof, [String(south.id), String(west.id)])

        // Once applied, a later move by the user is not undone on the next launch.
        var moved = rows; moved[0].slot = 0; moved[0].array = "AR-03"; moved[1].array = "AR-01"
        try db.setPanelOrientations(moved)
        XCTAssertEqual(try db.applyPanelCorrection(c, layout: layout), .alreadyApplied)
        XCTAssertEqual(try db.panelOrientations().map(\.array), ["AR-03", "AR-01"])
    }

    func testArrayOnlyCorrectionKeepsPlaceholderSlot() throws {
        let db = try SunPulseDatabase.inMemory()
        let layout = RoofLayout(origin: .init(0, 0), pixelsPerMeter: 20, outline: [], ridges: [], eaveHeight: 2.8, ridgeHeight: 3.6,
                                panelBaseHeight: 3, panelLength: 1.6, panelWidth: 1, tilt: 18,
                                arrays: [.init(group: "AR-03", azimuth: 270, slots: [.init(1, 1), .init(2, 1)])])
        try db.setRoofLayout(layout)
        try db.setPanelOrientations([PanelOrientation(serial: "A", probabilities: [0, 1, 0, 0], array: "AR-03", slot: 0, confirmed: true),
                                     PanelOrientation(serial: "B", probabilities: [0, 1, 0, 0], array: "AR-03", slot: 1, confirmed: true)])
        let c = PanelCorrections.Correction(id: "w", source: "阴影顺序", panels: [
            .init(serial: "A", array: "AR-03", slot: 1, slotConfirmed: false, slotBasis: "shading"),
            .init(serial: "B", array: "AR-03", slot: 0, slotConfirmed: false, slotBasis: "shading")])
        XCTAssertEqual(try db.applyPanelCorrection(c, layout: layout), .applied)
        let rows = try db.panelOrientations()
        XCTAssertEqual(rows.map(\.slot), [1, 0])
        XCTAssertTrue(rows.allSatisfy { $0.arrayConfirmed && !$0.slotConfirmed && $0.slotBasis == "shading" })
        // Round trip through the general writer keeps the new columns.
        try db.setPanelOrientations(rows)
        XCTAssertEqual(try db.panelOrientations(), rows)
    }

    /// A later inference can take back slots an earlier correction confirmed: the panels rotate through
    /// slots this correction vacates, keep their array confirmation and become inferred again.
    func testLaterCorrectionUnconfirmsSlotsAndRotates() throws {
        let db = try SunPulseDatabase.inMemory()
        let layout = RoofLayout(origin: .init(0, 0), pixelsPerMeter: 20, outline: [], ridges: [], eaveHeight: 2.8, ridgeHeight: 3.6,
                                panelBaseHeight: 3, panelLength: 1.6, panelWidth: 1, tilt: 18,
                                arrays: [.init(group: "AR-03", azimuth: 270, slots: [.init(1, 1), .init(2, 1), .init(3, 1), .init(4, 1)])])
        try db.setRoofLayout(layout)
        try db.setPanelOrientations([
            PanelOrientation(serial: "A", probabilities: [0, 1, 0, 0], array: "AR-03", slot: 0, confirmed: true, arrayConfirmed: true, slotBasis: "shading"),
            PanelOrientation(serial: "B", probabilities: [0, 1, 0, 0], array: "AR-03", slot: 1, confirmed: true, slotConfirmed: true, arrayConfirmed: true),
            PanelOrientation(serial: "C", probabilities: [0, 1, 0, 0], array: "AR-03", slot: 2, confirmed: true, slotConfirmed: true, arrayConfirmed: true),
            PanelOrientation(serial: "D", probabilities: [0, 1, 0, 0], array: "AR-03", slot: 3, confirmed: true, arrayConfirmed: true, slotBasis: "shading")])
        let g = PanelOrientation.SlotBasis.shadeGeometry
        let c = PanelCorrections.Correction(id: "geo", source: "推测", panels: [
            .init(serial: "A", array: "AR-03", slot: 0, slotConfirmed: false, slotBasis: g),
            .init(serial: "B", array: "AR-03", slot: 2, slotConfirmed: false, slotBasis: g),
            .init(serial: "C", array: "AR-03", slot: 3, slotConfirmed: false, slotBasis: g),
            .init(serial: "D", array: "AR-03", slot: 1, slotConfirmed: false, slotBasis: g)])
        XCTAssertEqual(try db.applyPanelCorrection(c, layout: layout), .applied)
        let rows = try db.panelOrientations()
        XCTAssertEqual(rows.map(\.slot), [0, 2, 3, 1])
        XCTAssertTrue(rows.allSatisfy { $0.confirmed && $0.arrayConfirmed && !$0.slotConfirmed && $0.slotBasis == g })
        XCTAssertEqual(try db.applyPanelCorrection(c, layout: layout), .alreadyApplied)
    }

    func testRefusedCorrectionChangesNothing() throws {
        let db = try SunPulseDatabase.inMemory()
        let layout = RoofLayout(origin: .init(0, 0), pixelsPerMeter: 20, outline: [], ridges: [], eaveHeight: 2.8, ridgeHeight: 3.6,
                                panelBaseHeight: 3, panelLength: 1.6, panelWidth: 1, tilt: 18,
                                arrays: [.init(group: "AR-01", azimuth: 180, slots: [.init(1, 1)])])
        try db.setPanelOrientations([PanelOrientation(serial: "A", probabilities: [1, 0, 0, 0], array: "AR-01", slot: 0)])
        let c = PanelCorrections.Correction(id: "bad", source: "x", panels: [.init(serial: "Q", array: "AR-01", slot: 0)])
        XCTAssertEqual(try db.applyPanelCorrection(c, layout: layout), .refused("unknown panel …Q"))
        XCTAssertNil(try db.settings()["roof.correction.bad"])
        XCTAssertFalse(try db.panelOrientations()[0].confirmed)
    }

    func testSlotConfirmationTouchesOnlyThatPanel() throws {
        let db = try SunPulseDatabase.inMemory()
        let layout = RoofLayout(origin: .init(0, 0), pixelsPerMeter: 20, outline: [], ridges: [], eaveHeight: 2.8, ridgeHeight: 3.6,
                                panelBaseHeight: 3, panelLength: 1.6, panelWidth: 1, tilt: 18,
                                arrays: [.init(group: "AR-03", azimuth: 270, slots: [.init(1, 1), .init(2, 2)])])
        try db.setRoofLayout(layout)
        let west = try db.addPanelGroup(name: "AR-03 西", orientation: "W")
        try db.writer.write { d in
            for s in ["WA", "WB"] { try SunPulseDatabase.touchDevice(d, serial: s, type: "inverter", kind: nil, model: nil, ts: 1) }
        }
        try db.setPanelOrientations([
            PanelOrientation(serial: "WA", probabilities: [0, 1, 0, 0], array: "AR-03", slot: 0, confirmed: true, arrayConfirmed: true,
                             slotBasis: PanelOrientation.SlotBasis.shadeGeometry),
            PanelOrientation(serial: "WB", probabilities: [0, 1, 0, 0], array: "AR-03", slot: 1, confirmed: true, arrayConfirmed: true,
                             slotBasis: PanelOrientation.SlotBasis.shadeGeometry),
            PanelOrientation(serial: "XX", probabilities: [0, 1, 0, 0], array: "AR-03", slot: 7)], // slot not in the layout
            source: "inferred", now: Date(timeIntervalSince1970: 100))
        let before = try db.panelOrientations()
        let rev = try db.settingsRevision()

        XCTAssertTrue(try db.setSlotConfirmed(serial: "WA", true, source: "用户确认 2026-11-27 10:15", now: Date(timeIntervalSince1970: 200)))
        var rows = try db.panelOrientations()
        XCTAssertTrue(rows[0].slotConfirmed)
        XCTAssertEqual(rows[0].slot, 0)
        XCTAssertEqual(rows[0].slotBasis, PanelOrientation.SlotBasis.shadeGeometry) // kept for an undo
        XCTAssertEqual(Array(rows[1...]), Array(before[1...]))                      // nothing else moved
        let meta = try db.writer.read { try Row.fetchAll($0, sql: "SELECT source, updated FROM panel_orientation ORDER BY serial") }
        XCTAssertEqual(meta.map { $0["source"] as String }, ["用户确认 2026-11-27 10:15", "inferred", "inferred"])
        XCTAssertEqual(meta.map { $0["updated"] as Int64 }, [200, 100, 100])
        XCTAssertEqual(try db.writer.read { try String.fetchOne($0, sql: "SELECT roof FROM device WHERE serial = 'WA'") }, String(west.id))
        XCTAssertGreaterThan(try db.settingsRevision(), rev)

        // Again, an unknown serial, or a slot outside the layout: nothing is written.
        XCTAssertFalse(try db.setSlotConfirmed(serial: "WA", true, source: "x"))
        XCTAssertFalse(try db.setSlotConfirmed(serial: "NOPE", true, source: "x"))
        XCTAssertFalse(try db.setSlotConfirmed(serial: "XX", true, source: "x"))
        XCTAssertFalse(try db.setSlotConfirmed(serial: "WB", false, source: "x")) // not confirmed yet

        // Undo: back to inferred; facing and array stay confirmed.
        XCTAssertTrue(try db.setSlotConfirmed(serial: "WA", false, source: "用户撤销槽位确认 2026-11-27 10:16"))
        rows = try db.panelOrientations()
        XCTAssertFalse(rows[0].slotConfirmed)
        XCTAssertTrue(rows[0].confirmed && rows[0].arrayConfirmed)
        XCTAssertEqual(rows[0].slotBasis, PanelOrientation.SlotBasis.shadeGeometry)
        XCTAssertEqual(Array(rows[1...]), Array(before[1...]))
    }
}
