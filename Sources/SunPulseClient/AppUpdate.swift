import Foundation

/// In-app update from a locally built SunPulse.app (default `~/WorkSpace/SunPulse/build/SunPulse.app`).
/// Pure rules here; the app does the copying and starts `Contents/Resources/update.sh`.
public enum AppUpdate {
    public static let bundleID = "app.sunpulse"
    public static let agentLabel = "app.sunpulse.sunpulsed"

    /// Post-update health check: the running sunpulsed is this app's own. With a build number (from
    /// 0.11.19) it must be exactly this build, so a rebuild with the same version still waits for the
    /// new sunpulsed; an older sunpulsed without one is matched by version only.
    public static func daemonMatches(version: String?, build: String?, appVersion: String, appBuild: String) -> Bool {
        if let build { return build == appBuild }
        return version == appVersion
    }

    public static var defaultSource: String {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("WorkSpace/SunPulse/build/SunPulse.app").path
    }

    public struct Candidate: Equatable, Sendable {
        public var version: String
        public var build: String
        public init(version: String, build: String) { self.version = version; self.build = build }
        public var display: String { "\(version) (\(build))" }
    }

    public enum Rejection: Error, Equatable, Sendable {
        case unreadable
        case wrongBundle(String)
        case olderVersion(String)
        case notNewer(String)
    }

    /// Build numbers are yyyyMMddHHmm; compared numerically (a non-numeric current build, e.g.
    /// "dev", is never updated in place).
    /// Hands-off install rule: app in the background, unused for `delay`, and the new build has
    /// been sitting there unchanged for `delay` (so a build that is still being written is skipped).
    public static func shouldAutoInstall(appActive: Bool, idleFor: TimeInterval, candidateAge: TimeInterval,
                                         delay: TimeInterval = 120) -> Bool {
        !appActive && idleFor >= delay && candidateAge >= delay
    }

    public static func isNewer(build: String, than current: String) -> Bool {
        guard let a = Int64(build), let b = Int64(current) else { return false }
        return a > b
    }

    /// Dotted version comparison, missing parts = 0 ("0.3" == "0.3.0").
    public static func compareVersions(_ a: String, _ b: String) -> ComparisonResult {
        let x = a.split(separator: ".").map { Int($0) ?? 0 }, y = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(x.count, y.count) {
            let l = i < x.count ? x[i] : 0, r = i < y.count ? y[i] : 0
            if l != r { return l < r ? .orderedAscending : .orderedDescending }
        }
        return .orderedSame
    }

    /// Checks a candidate's Info.plist against the running app.
    public static func validate(info: [String: Any]?, currentVersion: String, currentBuild: String) -> Result<Candidate, Rejection> {
        guard let info, let id = info["CFBundleIdentifier"] as? String,
              let version = info["CFBundleShortVersionString"] as? String,
              let build = info["CFBundleVersion"] as? String else { return .failure(.unreadable) }
        guard id == bundleID else { return .failure(.wrongBundle(id)) }
        guard compareVersions(version, currentVersion) != .orderedAscending else { return .failure(.olderVersion(version)) }
        guard isNewer(build: build, than: currentBuild) else { return .failure(.notNewer(build)) }
        return .success(Candidate(version: version, build: build))
    }

    public static func info(atApp path: String) -> [String: Any]? {
        let url = URL(fileURLWithPath: path).appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: url) else { return nil }
        return (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any]
    }

    /// `/bin/sh update.sh <pid> <staged.app> <dest.app> <agent label> <error file>`
    public static func scriptArguments(script: String, pid: Int32, staged: String, destination: String,
                                       errorFile: String, label: String = agentLabel) -> [String] {
        [script, String(pid), staged, destination, label, errorFile]
    }
}
