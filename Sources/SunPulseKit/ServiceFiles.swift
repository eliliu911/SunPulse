import Foundation

/// The PVS6 password typed by the user in Settings: `~/Library/Application Support/SunPulse/pvs-password`
/// (directory 0700, file 0600, atomic write). The owner chose a file over the Keychain (it is the
/// gateway's local password, not a secret account credential). SunPulse never logs or copies it.
public enum PasswordFile {
    public static var defaultURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("SunPulse/pvs-password")
    }
    public static func store(_ url: URL = defaultURL) -> TokenFile { TokenFile(url: url) }
}

/// sunpulsed as a per-user LaunchAgent managed by the app.
public enum LaunchAgent {
    public static let label = "app.sunpulse.sunpulsed"
    public static let plistName = label + ".plist"
    /// Argument that tells sunpulsed it runs under launchd (log to files, quiet exits).
    public static let launchdFlag = "--launchd"

    public static var logDirectory: URL {
        FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0].appendingPathComponent("Logs/SunPulse")
    }
    public static var logURL: URL { logDirectory.appendingPathComponent("sunpulsed.log") }
    public static var errorLogURL: URL { logDirectory.appendingPathComponent("sunpulsed.err.log") }
    public static var userAgentURL: URL {
        FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("LaunchAgents/\(plistName)")
    }

    /// Exit codes. 0 = configuration missing (password / host) or another instance already runs:
    /// launchd must not restart it (KeepAlive SuccessfulExit=false only restarts failures).
    public enum Exit: Int32 { case notConfigured = 0, failure = 1 }

    /// The agent definition. `bundleProgram` (path inside the app, for SMAppService) or `program`
    /// (absolute path, for a plist in ~/Library/LaunchAgents). Logs are opened by sunpulsed itself
    /// (launchd does not expand ~ in StandardOutPath).
    public static func plist(program: String? = nil, bundleProgram: String? = nil) -> [String: Any] {
        var p: [String: Any] = [
            "Label": label,
            "RunAtLoad": true,
            "KeepAlive": ["SuccessfulExit": false],
            "ThrottleInterval": 10,
            "LimitLoadToSessionType": "Aqua",
            "ProcessType": "Standard",
        ]
        if let bundleProgram {
            p["BundleProgram"] = bundleProgram
            p["ProgramArguments"] = ["sunpulsed", launchdFlag]
        } else {
            p["ProgramArguments"] = [program ?? "sunpulsed", launchdFlag]
        }
        return p
    }

    public static func plistData(program: String? = nil, bundleProgram: String? = nil) throws -> Data {
        try PropertyListSerialization.data(fromPropertyList: plist(program: program, bundleProgram: bundleProgram),
                                           format: .xml, options: 0)
    }
}

extension LaunchAgent {
    /// EX_CONFIG: launchd cannot use the registration (e.g. it still points at a replaced app bundle).
    public static let exConfig: Int32 = 78

    /// `key = value` from `launchctl print` output.
    public static func printField(_ key: String, in text: String) -> String? {
        text.split(separator: "\n").lazy.map { $0.trimmingCharacters(in: .whitespaces) }
            .first { $0.hasPrefix(key + " = ") }.map { String($0.dropFirst(key.count + 3)) }
    }

    /// Register again when launchd refused the job (78) or the registration came from another build.
    public static func needsReregistration(lastExit: Int32?, registeredBuild: String?, appBuild: String) -> Bool {
        if lastExit == exConfig { return true }
        if let r = registeredBuild, r != appBuild { return true }
        return false
    }
}
