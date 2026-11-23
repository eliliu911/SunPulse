import XCTest
import SunPulseKit

final class VersionTests: XCTestCase {
    /// Version.swift must match ./VERSION (run scripts/gen-version.sh after editing VERSION).
    func testVersionMatchesVersionFile() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let file = try String(contentsOf: root.appendingPathComponent("VERSION"), encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertEqual(SunPulseVersion.version, file)
        XCTAssertNotNil(file.range(of: #"^\d+\.\d+\.\d+$"#, options: .regularExpression))
    }
}
