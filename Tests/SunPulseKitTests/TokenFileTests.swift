import XCTest
@testable import SunPulseKit

final class TokenFileTests: XCTestCase {
    var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("sunpulse-token-\(UUID().uuidString)/SunPulse")
    }
    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir.deletingLastPathComponent())
    }

    func mode(_ url: URL) throws -> Int {
        (try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber)?.intValue ?? -1
    }

    func testMissingFileReadsNil() throws {
        XCTAssertNil(try TokenFile(url: dir.appendingPathComponent("api-token")).read())
    }

    func testWriteSetsPermissionsAndRoundTrips() throws {
        let f = TokenFile(url: dir.appendingPathComponent("api-token"))
        try f.write("abc123")
        XCTAssertEqual(try f.read(), "abc123")
        XCTAssertEqual(try mode(f.url), 0o600)
        XCTAssertEqual(try mode(dir), 0o700)
        try f.write("def456") // atomic replace keeps 0600 and leaves no temp files
        XCTAssertEqual(try f.read(), "def456")
        XCTAssertEqual(try mode(f.url), 0o600)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path), ["api-token"])
    }

    func testTightensExistingDirectory() throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o755])
        try TokenFile(url: dir.appendingPathComponent("api-token")).write("x")
        XCTAssertEqual(try mode(dir), 0o700)
    }

    func testLoadOrCreateMigratesOnceThenIgnoresLegacy() throws {
        let f = TokenFile(url: dir.appendingPathComponent("api-token"))
        XCTAssertEqual(try f.loadOrCreate(migrating: { "legacy-keychain-token" }), "legacy-keychain-token")
        var legacyCalled = false
        XCTAssertEqual(try f.loadOrCreate(migrating: { legacyCalled = true; return "other" }), "legacy-keychain-token")
        XCTAssertFalse(legacyCalled, "legacy source must not be read once the file exists")
    }

    func testLoadOrCreateGeneratesWhenNoLegacy() throws {
        let f = TokenFile(url: dir.appendingPathComponent("api-token"))
        let t = try f.loadOrCreate()
        XCTAssertEqual(t.count, 64)
        XCTAssertTrue(t.allSatisfy(\.isHexDigit))
        XCTAssertEqual(try f.read(), t)
        XCTAssertEqual(try mode(f.url), 0o600)
        XCTAssertNotEqual(TokenFile.generate(), TokenFile.generate())
    }
}
