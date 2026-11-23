import XCTest
@testable import SunPulseKit
@testable import SunPulseStore

final class SettingsStoreTests: XCTestCase {
    let t0 = Date(timeIntervalSince1970: 1_795_392_000)

    func inverter(_ sn: String) -> InverterReading {
        InverterReading(serial: sn, model: "AC_Module_Type_H", measuredAt: t0, acKW: 0.25, acVolts: 240, acAmps: nil,
                        frequencyHz: 60, heatsinkC: 30, lifetimeKWh: 100, dcVolts: nil, dcAmps: nil, dcKW: nil)
    }

    func roofs(_ db: SunPulseDatabase) throws -> [String?] {
        try db.writer.read { db in
            try String?.fetchAll(db, sql: "SELECT roof FROM device WHERE type = 'inverter' ORDER BY serial")
        }
    }

    func testSettingsRoundTripAndRevision() throws {
        let db = try SunPulseDatabase.inMemory()
        XCTAssertTrue(try db.settings().isEmpty) // neutral: nothing configured
        XCTAssertEqual(try db.settingsRevision(), 0)
        try db.setSettings([SiteSettings.Key.host: "pvs.example", SiteSettings.Key.ratedKW: "7.848"])
        XCTAssertEqual(try db.settingsRevision(), 1)
        let s = SiteSettings(try db.settings())
        XCTAssertEqual(s.host, "pvs.example")
        XCTAssertEqual(s.ratedKW, 7.848)
        try db.setSettings([SiteSettings.Key.ratedKW: nil]) // nil removes → back to the estimate
        XCTAssertEqual(try db.settingsRevision(), 2)
        XCTAssertNil(SiteSettings(try db.settings()).ratedKW)
    }

    func testGroupsAssignAndDelete() throws {
        let db = try SunPulseDatabase.inMemory()
        _ = try db.insertInverters(["E1", "E2", "E3"].map(inverter), at: t0)
        let a = try db.addPanelGroup(name: "Front", orientation: "S")
        let b = try db.addPanelGroup(name: "Back")
        XCTAssertEqual(try db.panelGroups().map(\.name), ["Front", "Back"])
        try db.assignPanels(["E1", "E3"], to: a.id)
        try db.assignPanels(["E2"], to: b.id)
        XCTAssertEqual(try roofs(db), [String(a.id), String(b.id), String(a.id)])
        var renamed = b; renamed.name = "Garage"; renamed.orientation = "W"
        try db.updatePanelGroup(renamed)
        XCTAssertEqual(try db.panelGroups().last, renamed)
        try db.deletePanelGroup(id: a.id)
        XCTAssertEqual(try roofs(db), [nil, String(b.id), nil]) // its panels are unassigned again
        XCTAssertEqual(try db.panelGroups().count, 1)
    }

    func testPendingSplitAppliesOnceWhenPanelsAppear() throws {
        let db = try SunPulseDatabase.inMemory()
        let a = try db.addPanelGroup(name: "S"), b = try db.addPanelGroup(name: "W")
        try db.setSettings([SiteSettings.Key.pendingGroupSplit: "half"])
        XCTAssertFalse(try db.applyPendingGroupSplit()) // no panels yet (night): keep waiting
        XCTAssertNotNil(try db.settings()[SiteSettings.Key.pendingGroupSplit])
        _ = try db.insertInverters(["E1", "E2", "E3", "E4", "E5"].map(inverter), at: t0)
        XCTAssertTrue(try db.applyPendingGroupSplit())
        XCTAssertEqual(try roofs(db), [a.id, a.id, a.id, b.id, b.id].map { String($0) })
        XCTAssertNil(try db.settings()[SiteSettings.Key.pendingGroupSplit])
        // Once only: a later reassignment is never overwritten.
        try db.assignPanels(["E1"], to: b.id)
        XCTAssertFalse(try db.applyPendingGroupSplit())
        XCTAssertEqual(try roofs(db).first, String(b.id))
    }

    func testPendingSplitWithCount() throws {
        let db = try SunPulseDatabase.inMemory()
        let a = try db.addPanelGroup(name: "S"), b = try db.addPanelGroup(name: "W")
        _ = try db.insertInverters(["E1", "E2", "E3"].map(inverter), at: t0)
        try db.setSettings([SiteSettings.Key.pendingGroupSplit: "1"])
        XCTAssertTrue(try db.applyPendingGroupSplit())
        XCTAssertEqual(try roofs(db), [String(a.id), String(b.id), String(b.id)])
    }

    /// The gateway lists no microinverters at night; the device table keeps every panel seen by day.
    func testPanelsPersistWhenGatewayListsNone() throws {
        let db = try SunPulseDatabase.inMemory()
        _ = try db.insertInverters(["E1", "E2"].map(inverter), at: t0)
        _ = try db.insertInverters([], at: t0.addingTimeInterval(12 * 3600))
        XCTAssertEqual(try db.latestInverters().map(\.serial), ["E1", "E2"])
    }
}
