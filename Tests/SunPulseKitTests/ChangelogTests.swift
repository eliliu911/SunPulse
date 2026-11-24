import XCTest
@testable import SunPulseKit

final class ChangelogTests: XCTestCase {
    func testParse() {
        let text = """
        # Changelog
        intro - not a bullet
        ## [0.5.0] - 2026-11-23

        Build note.
        ### 简体中文
        - 新功能
        - 修复
        ### English
        - New feature
        ## [0.4.0] - 2026-11-22
        ### English
        - Only English
        """
        let e = Changelog.parse(text)
        XCTAssertEqual(e.map(\.version), ["0.5.0", "0.4.0"])
        XCTAssertEqual(e[0].date, "2026-11-23")
        XCTAssertEqual(e[0].zh, ["新功能", "修复"])
        XCTAssertEqual(e[0].en, ["New feature"])
        XCTAssertEqual(e[1].bullets(english: false), ["Only English"]) // falls back
        XCTAssertTrue(Changelog.hasEntry("0.4.0", in: text))
        XCTAssertFalse(Changelog.hasEntry("0.4.1", in: text))
    }

    /// The repository's CHANGELOG.md has an entry, with both languages, for the current VERSION.
    func testRepositoryChangelogCoversVersion() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let text = try String(contentsOf: root.appendingPathComponent("CHANGELOG.md"), encoding: .utf8)
        let v = try String(contentsOf: root.appendingPathComponent("VERSION"), encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        let e = try XCTUnwrap(Changelog.parse(text).first)
        XCTAssertEqual(e.version, v, "newest CHANGELOG entry must be VERSION")
        XCTAssertFalse(e.zh.isEmpty); XCTAssertFalse(e.en.isEmpty)
        XCTAssertNotNil(e.date.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression))
    }
}
