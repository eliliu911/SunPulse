import XCTest
@testable import SunPulseClient

final class AppUpdateTests: XCTestCase {
    func info(_ id: String = "app.sunpulse", _ v: String = "0.3.0", _ b: String = "202611222300") -> [String: Any] {
        ["CFBundleIdentifier": id, "CFBundleShortVersionString": v, "CFBundleVersion": b]
    }

    func testBuildComparison() {
        XCTAssertTrue(AppUpdate.isNewer(build: "202611222300", than: "202611222226"))
        XCTAssertFalse(AppUpdate.isNewer(build: "202611222226", than: "202611222226"))
        XCTAssertFalse(AppUpdate.isNewer(build: "202611212359", than: "202611222226"))
        XCTAssertFalse(AppUpdate.isNewer(build: "202611222300", than: "dev"))
        XCTAssertFalse(AppUpdate.isNewer(build: "abc", than: "202611222226"))
    }

    func testVersionComparison() {
        XCTAssertEqual(AppUpdate.compareVersions("0.3", "0.3.0"), .orderedSame)
        XCTAssertEqual(AppUpdate.compareVersions("0.3.1", "0.3.0"), .orderedDescending)
        XCTAssertEqual(AppUpdate.compareVersions("0.10.0", "0.9.9"), .orderedDescending)
        XCTAssertEqual(AppUpdate.compareVersions("0.2.9", "0.3.0"), .orderedAscending)
    }

    func testValidation() {
        let cur = ("0.3.0", "202611222226")
        XCTAssertEqual(try? AppUpdate.validate(info: info(), currentVersion: cur.0, currentBuild: cur.1).get(),
                       AppUpdate.Candidate(version: "0.3.0", build: "202611222300"))
        XCTAssertEqual(AppUpdate.validate(info: info("app.sunpulse.dev"), currentVersion: cur.0, currentBuild: cur.1),
                       .failure(.wrongBundle("app.sunpulse.dev")))
        XCTAssertEqual(AppUpdate.validate(info: info("app.sunpulse", "0.2.9"), currentVersion: cur.0, currentBuild: cur.1),
                       .failure(.olderVersion("0.2.9")))
        XCTAssertEqual(AppUpdate.validate(info: info("app.sunpulse", "0.3.0", "202611222226"), currentVersion: cur.0, currentBuild: cur.1),
                       .failure(.notNewer("202611222226")))
        XCTAssertEqual(AppUpdate.validate(info: nil, currentVersion: cur.0, currentBuild: cur.1), .failure(.unreadable))
        XCTAssertEqual(AppUpdate.validate(info: ["CFBundleIdentifier": "app.sunpulse"], currentVersion: cur.0, currentBuild: cur.1),
                       .failure(.unreadable))
    }

    func testScriptArguments() {
        let args = AppUpdate.scriptArguments(script: "/Applications/SunPulse.app/Contents/Resources/update.sh", pid: 4242,
                                             staged: "/tmp/x y/SunPulse.app", destination: "/Applications/SunPulse.app",
                                             errorFile: "/Users/u/Library/Application Support/SunPulse/update-error.txt")
        XCTAssertEqual(args, ["/Applications/SunPulse.app/Contents/Resources/update.sh", "4242", "/tmp/x y/SunPulse.app",
                              "/Applications/SunPulse.app", "app.sunpulse.sunpulsed",
                              "/Users/u/Library/Application Support/SunPulse/update-error.txt"])
    }

    func testAutoInstallOnlyWhenIdleInBackground() {
        XCTAssertTrue(AppUpdate.shouldAutoInstall(appActive: false, idleFor: 130, candidateAge: 125))
        XCTAssertFalse(AppUpdate.shouldAutoInstall(appActive: true, idleFor: 600, candidateAge: 600))  // in use
        XCTAssertFalse(AppUpdate.shouldAutoInstall(appActive: false, idleFor: 60, candidateAge: 600))  // just used
        XCTAssertFalse(AppUpdate.shouldAutoInstall(appActive: false, idleFor: 600, candidateAge: 30))  // build just appeared
    }

    /// 0.11.19: after an update, sunpulsed must be this exact build when it reports one.
    func testDaemonMatchesByBuildWhenKnown() {
        XCTAssertTrue(AppUpdate.daemonMatches(version: "0.11.19", build: "202611272100", appVersion: "0.11.19", appBuild: "202611272100"))
        XCTAssertFalse(AppUpdate.daemonMatches(version: "0.11.19", build: "202611272055", appVersion: "0.11.19", appBuild: "202611272100"),
                       "a rebuild with the same version still waits for its own sunpulsed")
        XCTAssertTrue(AppUpdate.daemonMatches(version: "0.11.18", build: nil, appVersion: "0.11.18", appBuild: "202611272100"))
        XCTAssertFalse(AppUpdate.daemonMatches(version: "0.11.17", build: nil, appVersion: "0.11.18", appBuild: "202611272100"))
    }
}
