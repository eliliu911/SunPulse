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
        mode = Self.field("managed_by", in: out) == "com.apple.xpc.ServiceManagement" ? .smAppService : .userAgent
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
        // Registered with the other mechanism than this build should use (e.g. SMAppService on an ad-hoc build).
        if let mode, state != .notLoaded, mode != preferredMode {
            if case .running = state, mode == .userAgent { return false }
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
    @ObservationIgnored private var bootstrapTask: Task<Void, Never>?
    /// `bootstrapIfNeeded` once per launch, in its own task (a view's `.task` may be cancelled when
    /// the window closes).
    func bootstrapOnce() {
        guard bootstrapTask == nil else { return }
        bootstrapTask = Task { await bootstrapIfNeeded() }
    }

    func bootstrapIfNeeded() async {
        Self.clearQuarantine()
        await refresh()
        guard autoStart, helperURL != nil else { return }
        // Not loaded (e.g. update.sh booted the old job out) or stale: register from scratch, since
        // SMAppService.register() on an "enabled" item may not rebind it to this bundle.
        if state == .notLoaded || needsRepair { await perform { await self.repairAndVerify() } }
        else { await refresh() }
        // After an update, update.sh boots the old job out just before reopening the app; launchd
        // may still list it (shutting down) at the first look, and then drop it — leaving no
        // sunpulsed at all (25 Nov 2026). Look again a few times and register if it is gone.
        for _ in 0..<3 {
            if case .running = state { return }
            try? await Task.sleep(nanoseconds: 10_000_000_000)
            guard autoStart else { return }
            await refresh()
            if case .running = state { return }
            if state == .notLoaded || needsRepair {
                NSLog("SunPulse: sunpulsed not loaded after launch; registering it")
                await perform { await self.repairAndVerify() }
                return
            }
        }
    }

    /// Start button: unregister → register → start when the registration is missing or stale.
    func start() async {
        await perform {
            await self.refresh()
            if self.state == .notLoaded || self.needsRepair { await self.repairAndVerify() }
            else { _ = await Self.launchctl(["kickstart", self.target]) }
        }
    }

    /// Reads `/api/v1/status` (set by the app); used for the self-check after registering.
    @ObservationIgnored var onlineCheck: (@MainActor () async -> Bool)?
    /// Shown in Settings: the self-check switched mechanisms.
    var fallbackNote: String?

    private func reregister(_ requested: Mode? = nil) async {
        NSLog("SunPulse: registering sunpulsed again via \((requested ?? preferredMode).rawValue) (state \(state), registered build \(registeredBuild ?? "-"), app build \(AppVersion.build))")
        await unregister()
        try? await Task.sleep(nanoseconds: 500_000_000)
        await register(requested)
    }

    /// Re-register, then check the API after 15 s; if it is still not up, try the other mechanism once.
    private func repairAndVerify() async {
        let first = preferredMode
        await reregister(first)
        _ = await Self.launchctl(["kickstart", target])
        guard let onlineCheck else { return }
        try? await Task.sleep(nanoseconds: 15_000_000_000)
        if await onlineCheck() { fallbackNote = nil; return }
        await refresh()
        if case .stopped(let code) = state, code == 0, !hasPasswordFile { return } // waiting for the password, not broken
        let other: Mode = first == .smAppService ? .userAgent : .smAppService
        guard other == .userAgent || FileManager.default.fileExists(atPath: bundledPlist.path) else { return }
        NSLog("SunPulse: sunpulsed not online 15 s after registering via \(first.rawValue); trying \(other.rawValue)")
        await reregister(other)
        _ = await Self.launchctl(["kickstart", target])
        UserDefaults.standard.set(other.rawValue, forKey: "service.mode")
        fallbackNote = String(format: L("service.fallback"), first.rawValue, other.rawValue)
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

    /// Which mechanism to use. SMAppService adds a launch constraint on the helper's code signature;
    /// with an ad-hoc signature (no Team ID) launchd refuses it ("Launch Constraint Violation",
    /// exit 78), so ad-hoc builds default to a plain ~/Library/LaunchAgents plist.
    var preferredMode: Mode {
        if let raw = UserDefaults.standard.string(forKey: "service.mode"), let m = Mode(rawValue: raw) { return m }
        return Self.hasTeamID && FileManager.default.fileExists(atPath: bundledPlist.path) ? .smAppService : .userAgent
    }

    nonisolated static var hasTeamID: Bool {
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { return false }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else { return false }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let dict = info as? [String: Any] else { return false }
        return (dict[kSecCodeInfoTeamIdentifier as String] as? String).map { !$0.isEmpty } ?? false
    }

    private func register(_ requested: Mode? = nil) async {
        let m = requested ?? preferredMode
        if m == .smAppService, await registerSMAppService() { return }
        await registerUserAgent()
    }

    /// true = registered (or waiting for approval).
    private func registerSMAppService() async -> Bool {
        guard FileManager.default.fileExists(atPath: bundledPlist.path) else { return false }
        await removeUserAgent() // never two definitions of the same label
        let svc = SMAppService.agent(plistName: LaunchAgent.plistName)
        do {
            try svc.register()
            needsApproval = svc.status == .requiresApproval
            mode = .smAppService
            return true
        } catch {
            needsApproval = svc.status == .requiresApproval
            if needsApproval { mode = .smAppService; return true }
            lastError = "SMAppService: \(error.localizedDescription)"
            return false
        }
    }

    /// Plain user LaunchAgent with the helper's absolute path (no launch constraint).
    private func registerUserAgent() async {
        guard let helper = helperURL else { return }
        await unregisterSMAppService()
        do {
            let url = LaunchAgent.userAgentURL
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try LaunchAgent.plistData(program: helper.path).write(to: url, options: .atomic)
            _ = await Self.launchctl(["bootout", target])
            let (code, out) = await Self.launchctl(["bootstrap", domain, url.path])
            if code != 0 { lastError = "launchctl bootstrap: \(out.trimmingCharacters(in: .whitespacesAndNewlines))" } else { lastError = nil }
            mode = .userAgent
            needsApproval = false
        } catch {
            lastError = error.localizedDescription
        }
    }

    /// Unregister and wait until launchd has really dropped the job (status .notRegistered and no
    /// `launchctl print`), so a following registration does not inherit the old one.
    private func unregisterSMAppService() async {
        guard FileManager.default.fileExists(atPath: bundledPlist.path) else { return }
        let svc = SMAppService.agent(plistName: LaunchAgent.plistName)
        if svc.status != .notRegistered && svc.status != .notFound { try? await svc.unregister() }
        for _ in 0..<25 {
            let (code, out) = await Self.launchctl(["print", target])
            let stillSM = code == 0 && Self.field("managed_by", in: out) == "com.apple.xpc.ServiceManagement"
            if !stillSM && svc.status != .enabled { return }
            if stillSM { _ = await Self.launchctl(["bootout", target]) }
            try? await Task.sleep(nanoseconds: 200_000_000)
        }
    }

    private func unregister() async {
        await unregisterSMAppService()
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
