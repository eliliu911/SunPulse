import AppKit
import Foundation
import Observation
import ServiceManagement
import SunPulseKit

/// Runs sunpulsed (bundled in Contents/Helpers) as the per-user LaunchAgent `app.sunpulse.sunpulsed`.
/// Prefers SMAppService (plist in Contents/Library/LaunchAgents); if that is unavailable (e.g. the
/// ad-hoc signature is refused) it writes ~/Library/LaunchAgents/app.sunpulse.sunpulsed.plist and
/// loads it with launchctl. KeepAlive restarts crashes only; a missing password exits 0 and waits.
@MainActor @Observable
final class ServiceController {
    enum State: Equatable {
        case unknown, unavailable, notLoaded
        case running(pid: Int32)
        /// Loaded but not running; exit code of the last run (0 = waiting for setup).
        case stopped(lastExit: Int32?)
    }
    enum Mode: String { case smAppService = "SMAppService", userAgent = "~/Library/LaunchAgents" }

    var state: State = .unknown
    /// `parent bundle version` launchd recorded when the agent was registered (SMAppService only).
    var registeredBuild: String?
    var mode: Mode?
    var lastError: String?
    /// SMAppService says the user must allow it in System Settings → Login Items.
    var needsApproval = false
    var busy = false
    /// "Run the background service at login" (default on): registered = starts at login and now.
    var autoStart: Bool {
        didSet { UserDefaults.standard.set(autoStart, forKey: "service.autoStart") }
    }

    @ObservationIgnored private let label = LaunchAgent.label
    @ObservationIgnored private var domain: String { "gui/\(getuid())" }
    @ObservationIgnored private var target: String { "\(domain)/\(label)" }

    init() {
        autoStart = UserDefaults.standard.object(forKey: "service.autoStart") as? Bool ?? true
    }

    /// sunpulsed inside this app; nil when running from `swift run` (no bundle).
    var helperURL: URL? {
        let u = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/sunpulsed")
        return FileManager.default.isExecutableFile(atPath: u.path) ? u : nil
    }
    private var bundledPlist: URL { Bundle.main.bundleURL.appendingPathComponent("Contents/Library/LaunchAgents/\(LaunchAgent.plistName)") }

    /// Whether a password was saved in Settings (only checks that the file is non-empty).
    var hasPasswordFile: Bool {
        let size = (try? FileManager.default.attributesOfItem(atPath: PasswordFile.defaultURL.path)[.size]) as? NSNumber
        return (size?.intValue ?? 0) > 0
    }

    // MARK: Status

    func refresh() async {
        guard helperURL != nil else { state = .unavailable; return }
        let (code, out) = await Self.launchctl(["print", target])
        guard code == 0 else { state = .notLoaded; registeredBuild = nil; return }
        state = Self.parse(out)
        registeredBuild = Self.field("parent bundle version", in: out)
    }

    /// EX_CONFIG: launchd could not use the registration (after the app was replaced, the agent
    /// still points at the old bundle, so the helper is "not found" or fails its cdhash constraint).
    static let exConfig = LaunchAgent.exConfig

    /// The registration belongs to another build of the app, or launchd refuses to spawn it.
    var needsRepair: Bool {
        var lastExit: Int32?
        if case .stopped(let code) = state { lastExit = code }
        if LaunchAgent.needsReregistration(lastExit: lastExit, registeredBuild: registeredBuild, appBuild: AppVersion.build) {
            return true
        }
        if mode == .smAppService || FileManager.default.fileExists(atPath: bundledPlist.path) {
            if case .running = state { return false }
            if SMAppService.agent(plistName: LaunchAgent.plistName).status == .notFound, state != .notLoaded { return true }
        }
        return false
    }

    nonisolated static func field(_ key: String, in text: String) -> String? { LaunchAgent.printField(key, in: text) }

    nonisolated static func parse(_ text: String) -> State {
        func value(_ key: String) -> String? { field(key, in: text) }
        if value("state") == "running", let pid = value("pid").flatMap({ Int32($0) }) { return .running(pid: pid) }
        return .stopped(lastExit: value("last exit code").flatMap { Int32($0.prefix { $0 == "-" || $0.isNumber }) })
    }

    // MARK: Actions

    /// Called at launch: keep the agent registered while auto start is on.
    /// Also repairs a stale registration (app replaced, new build, EX_CONFIG) by registering again.
    func bootstrapIfNeeded() async {
        Self.clearQuarantine()
        await refresh()
        guard autoStart, helperURL != nil else { return }
        // Not loaded (e.g. update.sh booted the old job out) or stale: register from scratch, since
        // SMAppService.register() on an "enabled" item may not rebind it to this bundle.
        if state == .notLoaded || needsRepair { await perform { await self.reregister() } }
        else { await refresh() }
    }

    /// Start button: unregister → register → start when the registration is missing or stale.
    func start() async {
        await perform {
            await self.refresh()
            if self.state == .notLoaded || self.needsRepair { await self.reregister() }
            _ = await Self.launchctl(["kickstart", self.target])
        }
    }

    private func reregister() async {
        NSLog("SunPulse: registering sunpulsed again (state \(state), registered build \(registeredBuild ?? "-"), app build \(AppVersion.build))")
        await unregister()
        try? await Task.sleep(nanoseconds: 500_000_000)
        await register()
    }

    /// A copy dragged from a download can carry com.apple.quarantine, which stops launchd from
    /// running the helper. Strip it from this app's own bundle only.
    nonisolated static func clearQuarantine() {
        let root = Bundle.main.bundleURL
        guard root.pathExtension == "app" else { return }
        let name = "com.apple.quarantine"
        var paths = [root.path]
        if let e = FileManager.default.enumerator(atPath: root.path) {
            for case let rel as String in e { paths.append(root.appendingPathComponent(rel).path) }
        }
        for p in paths where getxattr(p, name, nil, 0, 0, XATTR_NOFOLLOW) >= 0 {
            removexattr(p, name, XATTR_NOFOLLOW)
        }
    }

    func stop() async {
        await perform {
            // bootout unloads it until the next Start / login (KeepAlive would restart a killed job).
            _ = await Self.launchctl(["bootout", self.target])
        }
    }

    func restart() async {
        await perform {
            await self.refresh()
            if self.state == .notLoaded || self.needsRepair { await self.reregister() }
            _ = await Self.launchctl(["kickstart", "-k", self.target])
        }
    }

    /// Auto start switch: on = register (starts now and at login), off = unregister (stops it too).
    func setAutoStart(_ on: Bool) async {
        autoStart = on
        await perform {
            if on { await self.register() } else { await self.unregister() }
        }
    }

    private func perform(_ body: @escaping () async -> Void) async {
        busy = true; lastError = nil
        await body()
        try? await Task.sleep(nanoseconds: 700_000_000)
        await refresh()
        busy = false
    }

    private func register() async {
        guard let helper = helperURL else { return }
        if FileManager.default.fileExists(atPath: bundledPlist.path) {
            let svc = SMAppService.agent(plistName: LaunchAgent.plistName)
            do {
                try svc.register()
                needsApproval = svc.status == .requiresApproval
                mode = .smAppService
                await removeUserAgent() // never two definitions of the same label
                return
            } catch {
                needsApproval = svc.status == .requiresApproval
                if needsApproval { mode = .smAppService; return }
                lastError = "SMAppService: \(error.localizedDescription)"
            }
        }
        // Fallback: plain user LaunchAgent pointing at this app's helper.
        do {
            let url = LaunchAgent.userAgentURL
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try LaunchAgent.plistData(program: helper.path).write(to: url, options: .atomic)
            _ = await Self.launchctl(["bootout", target])
            let (code, out) = await Self.launchctl(["bootstrap", domain, url.path])
            if code != 0 { lastError = "launchctl bootstrap: \(out.trimmingCharacters(in: .whitespacesAndNewlines))" } else { lastError = nil }
            mode = .userAgent
        } catch {
            lastError = error.localizedDescription
        }
    }

    private func unregister() async {
        if FileManager.default.fileExists(atPath: bundledPlist.path) {
            try? await SMAppService.agent(plistName: LaunchAgent.plistName).unregister()
        }
        await removeUserAgent()
        _ = await Self.launchctl(["bootout", target])
    }

    private func removeUserAgent() async {
        let url = LaunchAgent.userAgentURL
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        _ = await Self.launchctl(["bootout", domain, url.path])
        try? FileManager.default.removeItem(at: url)
    }

    func openLoginItemsSettings() { SMAppService.openSystemSettingsLoginItems() }

    func openLog() {
        let logs = [LaunchAgent.errorLogURL, LaunchAgent.logURL].filter { FileManager.default.fileExists(atPath: $0.path) }
        if let f = logs.first { NSWorkspace.shared.open(f) } else {
            try? FileManager.default.createDirectory(at: LaunchAgent.logDirectory, withIntermediateDirectories: true)
            NSWorkspace.shared.open(LaunchAgent.logDirectory)
        }
    }

    /// Last lines of sunpulsed.err.log (startup errors such as a missing password).
    func errorTail(_ n: Int = 6) -> String {
        guard let data = try? Data(contentsOf: LaunchAgent.errorLogURL) else { return "" }
        return String(decoding: data.suffix(8192), as: UTF8.self)
            .split(separator: "\n").suffix(n).joined(separator: "\n")
    }

    /// Saves the password typed in Settings (0600 file) and (re)starts the service.
    func savePassword(_ password: String) async throws {
        try PasswordFile.store().write(password)
        await restart()
    }

    nonisolated static func launchctl(_ args: [String]) async -> (Int32, String) {
        await Task.detached {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/bin/launchctl")
            p.arguments = args
            let pipe = Pipe()
            p.standardOutput = pipe; p.standardError = pipe
            do { try p.run() } catch { return (-1, "\(error)") }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            return (p.terminationStatus, String(decoding: data, as: UTF8.self))
        }.value
    }
}
