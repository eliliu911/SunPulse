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

    func testResetRemovesTheAutoSplitOnly() throws {
        let db = try SunPulseDatabase.inMemory()
        _ = try db.insertInverters(["E1", "E2"].map(inverter), at: t0)
        let s = try db.addPanelGroup(name: "South", orientation: "S"), w = try db.addPanelGroup(name: "West", orientation: "W")
        try db.assignPanels(["E1"], to: s.id); try db.assignPanels(["E2"], to: w.id)
        try db.writer.write { try SunPulseDatabase.resetAutoGroups($0) }
        XCTAssertTrue(try db.panelGroups().isEmpty)
        XCTAssertEqual(try roofs(db), [nil, nil])
        // A layout the user made (three groups) is left alone.
        let a = try db.addPanelGroup(name: "A", orientation: "S"); _ = try db.addPanelGroup(name: "B", orientation: "W")
        _ = try db.addPanelGroup(name: "C", orientation: "E")
        try db.assignPanels(["E1"], to: a.id)
        try db.writer.write { try SunPulseDatabase.resetAutoGroups($0) }
        XCTAssertEqual(try db.panelGroups().count, 3)
        XCTAssertEqual(try roofs(db).first, String(a.id))
    }

    func testSiteSeedImportsOnceAndNeverOverrides() throws {
        let db = try SunPulseDatabase.inMemory()
        try db.setSettings([SiteSettings.Key.ratedKW: "7"])
        let seed = SiteSeed(id: "drawings-1", settings: [SiteSettings.Key.latitude: "34.1", SiteSettings.Key.ratedKW: "8",
                                                        "secret.passwordSet": "1"],
                            groups: [.init(name: "AR-01", azimuth: 180, tilt: 18, expectedCount: 4),
                                     .init(name: "AR-02", azimuth: 180, alternateAzimuth: 90, tilt: 18, expectedCount: 3)])
        XCTAssertTrue(try db.importSiteSeed(seed))
        let s = SiteSettings(try db.settings())
        XCTAssertEqual(s.latitude, 34.1)
        XCTAssertEqual(s.ratedKW, 7)            // the user's value wins
        XCTAssertNil(s["secret.passwordSet"])   // never from a seed
        let g = try db.panelGroups()
        XCTAssertEqual(g.map(\.name), ["AR-01", "AR-02"])
        XCTAssertEqual(g[1].alternateAzimuth, 90)
        XCTAssertEqual(g[0].orientation, "S")
        XCTAssertEqual(g[0].expectedCount, 4)
        XCTAssertFalse(try db.importSiteSeed(seed)) // once per id
        XCTAssertEqual(try db.panelGroups().count, 2)
    }

    func testSeedOverridesReplaceSetValuesOnce() throws {
        let db = try SunPulseDatabase.inMemory()
        try db.setSettings([SiteSettings.Key.latitude: "34.12", SiteSettings.Key.longitude: "-117.54", SiteSettings.Key.ratedKW: "7"])
        let seed = SiteSeed(id: "satellite-1", settings: [SiteSettings.Key.ratedKW: "8"],
                            overrides: [SiteSettings.Key.latitude: "34.1173", SiteSettings.Key.longitude: "-117.5393",
                                        SiteSettings.Key.roofAzimuthOffset: "0.5", "secret.passwordSet": "1"])
        XCTAssertTrue(try db.importSiteSeed(seed))
        let s = SiteSettings(try db.settings())
        XCTAssertEqual(s.latitude, 34.1173); XCTAssertEqual(s.longitude, -117.5393)
        XCTAssertEqual(s.roofAzimuthOffset, 0.5)
        XCTAssertEqual(s.ratedKW, 7)            // plain settings still never override
        XCTAssertNil(s["secret.passwordSet"])   // never from a seed
        try db.setSettings([SiteSettings.Key.latitude: "34.2"])
        XCTAssertFalse(try db.importSiteSeed(seed)) // once per id: a later change by the user stays
        XCTAssertEqual(SiteSettings(try db.settings()).latitude, 34.2)
    }

    /// 0.11.20: a write that changes nothing does not bump `_revision` (sunpulsed reloads on it).
    func testNoOpWriteKeepsRevision() throws {
        let db = try SunPulseDatabase.inMemory()
        try db.setSettings([SiteSettings.Key.ratedKW: "7"])
        let r = try db.settingsRevision()
        try db.setSettings([SiteSettings.Key.ratedKW: "7", "missing.key": nil])
        XCTAssertEqual(try db.settingsRevision(), r)
        try db.setSettings([SiteSettings.Key.ratedKW: "8"])
        XCTAssertEqual(try db.settingsRevision(), r + 1)
    }

    /// 0.11.20: the app and sunpulsed importing the same seed at once create the groups once.
    func testConcurrentSeedImportCreatesGroupsOnce() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("sp-seed-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appendingPathComponent("t.sqlite").path
        let a = try SunPulseDatabase(path: path), b = try SunPulseDatabase(path: path)
        let seed = SiteSeed(id: "race-1", settings: [:],
                            groups: [.init(name: "AR-01", azimuth: 180), .init(name: "AR-02", azimuth: 270)])
        let results = Box()
        DispatchQueue.concurrentPerform(iterations: 8) { i in
            if (try? (i % 2 == 0 ? a : b).importSiteSeed(seed)) == true { results.append("imported") }
        }
        XCTAssertEqual(results.items.count, 1)
        XCTAssertEqual(try a.panelGroups().map(\.name), ["AR-01", "AR-02"])
    }

    func testCoordinateTextKeepsFourDecimals() {
        XCTAssertEqual(SiteSettings.coordinateText(34.1173), "34.1173")
        XCTAssertEqual(SiteSettings.coordinateText(-117.5393), "-117.5393")
        XCTAssertEqual(SiteSettings.coordinateText(34.12), "34.12")
    }

    func testRoofAzimuthOffsetDefaultsAndClamps() {
        XCTAssertEqual(SiteSettings().roofAzimuthOffset, 0)
        XCTAssertEqual(SiteSettings([SiteSettings.Key.roofAzimuthOffset: "-3.5"]).roofAzimuthOffset, -3.5)
        XCTAssertEqual(SiteSettings([SiteSettings.Key.roofAzimuthOffset: "90"]).roofAzimuthOffset, 45)
        XCTAssertEqual(SiteSettings([SiteSettings.Key.roofAzimuthOffset: "x"]).roofAzimuthOffset, 0)
    }

    func testCompass() {
        XCTAssertEqual(PanelGroup.compass(0), "N"); XCTAssertEqual(PanelGroup.compass(90), "E")
        XCTAssertEqual(PanelGroup.compass(185), "S"); XCTAssertEqual(PanelGroup.compass(270), "W")
        XCTAssertEqual(PanelGroup.compass(350), "N"); XCTAssertEqual(PanelGroup.compass(-90), "W")
    }

    /// The gateway lists no microinverters at night; the device table keeps every panel seen by day.
    func testPanelsPersistWhenGatewayListsNone() throws {
        let db = try SunPulseDatabase.inMemory()
        _ = try db.insertInverters(["E1", "E2"].map(inverter), at: t0)
        _ = try db.insertInverters([], at: t0.addingTimeInterval(12 * 3600))
        XCTAssertEqual(try db.latestInverters().map(\.serial), ["E1", "E2"])
    }
}

final class Box: @unchecked Sendable {
    private let lock = NSLock()
    private var _items: [String] = []
    func append(_ s: String) { lock.withLock { _items.append(s) } }
    var items: [String] { lock.withLock { _items } }
}
