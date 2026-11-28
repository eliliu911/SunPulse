import AppKit
import SwiftUI
import SunPulseClient
import SunPulseKit

/// Watches a locally built SunPulse.app and installs it on request (blue banner, menu bar hint,
/// Settings › About). The swap itself runs in `Contents/Resources/update.sh` after the app quits.
@MainActor @Observable
final class Updater {
    var available: AppUpdate.Candidate?
    var busy = false
    var error: String?
    /// Message left by a failed update.sh run, shown once after relaunch.
    var lastFailure: String?

    var sourcePath: String {
        didSet {
            // Stored in the settings table (app.updateSource); the default path is not written.
            SiteStore.shared.set(SiteSettings.Key.updateSource, sourcePath == AppUpdate.defaultSource ? nil : sourcePath)
            check()
        }
    }

    @ObservationIgnored private var loop: Task<Void, Never>?
    /// When the current candidate was first seen; a build is only auto-installed once it has sat
    /// unchanged for a while (never half-copied).
    @ObservationIgnored private var candidateSince: (build: String, at: Date)?
    /// Last time the app was frontmost (or now, while it is).
    @ObservationIgnored private var lastActive = Date()
    @ObservationIgnored private var observers: [NSObjectProtocol] = []

    /// 自动安装更新（空闲时）: install without a tap when the app is in the background and has not been
    /// used for `idleDelay`. Stored in the settings table; on unless turned off.
    var autoInstall: Bool {
        didSet { SiteStore.shared.set(SiteSettings.Key.autoInstallUpdates, autoInstall ? nil : "0") }
    }
    static let idleDelay: TimeInterval = 120

    static var supportDir: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("SunPulse")
    }
    static var errorFile: URL { supportDir.appendingPathComponent("update-error.txt") }
    /// Written by update.sh while it waits for this build's health check (holds the build number).
    static var pendingFile: URL { supportDir.appendingPathComponent("update-pending") }
    /// Written here once the new build is healthy; update.sh then deletes the old version.
    static var okFile: URL { supportDir.appendingPathComponent("update-ok") }
    /// A build that failed its health check and was rolled back: never auto-installed again.
    static var failedBuildFile: URL { supportDir.appendingPathComponent("update-failed-build") }
    /// How long update.sh waits; the app gives up a little earlier.
    static let healthWindow: TimeInterval = 170

    /// sunpulsed's version, or nil while it does not answer (set by the app at start).
    /// sunpulsed's version and, from 0.11.19, the build of the bundle it runs from.
    @ObservationIgnored var daemonIdentity: (() async -> (version: String?, build: String?)?)?
    @ObservationIgnored private var failedBuild: String?
    @ObservationIgnored private var confirming: Task<Void, Never>?

    /// Only the installed release updates itself (not swift run, not the dev build).
    static var supported: Bool {
        #if DEBUG || SUNPULSE_DEV
        return false
        #else
        return Bundle.main.bundleIdentifier == AppUpdate.bundleID && helper != nil
        #endif
    }

    static var helper: URL? {
        let u = Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/update.sh")
        return FileManager.default.fileExists(atPath: u.path) ? u : nil
    }

    init() {
        sourcePath = SiteStore.shared.settings[SiteSettings.Key.updateSource] ?? AppUpdate.defaultSource
        autoInstall = SiteStore.shared.settings.bool(SiteSettings.Key.autoInstallUpdates) ?? true
        if let text = try? String(contentsOf: Self.errorFile, encoding: .utf8) {
            lastFailure = text.trimmingCharacters(in: .whitespacesAndNewlines)
            try? FileManager.default.removeItem(at: Self.errorFile)
        }
        failedBuild = (try? String(contentsOf: Self.failedBuildFile, encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Right after an update: once this build's own sunpulsed answers with this version, tell the
    /// waiting update.sh (it then removes the old version). Without that it rolls back.
    private func confirmUpdateIfPending() {
        guard confirming == nil,
              let pending = try? String(contentsOf: Self.pendingFile, encoding: .utf8),
              pending.trimmingCharacters(in: .whitespacesAndNewlines) == AppVersion.build else { return }
        confirming = Task { [weak self] in
            let started = Date()
            while !Task.isCancelled, Date().timeIntervalSince(started) < Self.healthWindow {
                if let id = await self?.daemonIdentity?(),
                   AppUpdate.daemonMatches(version: id.version, build: id.build,
                                           appVersion: AppVersion.version, appBuild: AppVersion.build) {
                    try? Data(AppVersion.build.utf8).write(to: Self.okFile)
                    return
                }
                try? await Task.sleep(nanoseconds: 2_000_000_000)
            }
        }
    }

    func start() {
        guard loop == nil, Self.supported else { return }
        confirmUpdateIfPending()
        let nc = NotificationCenter.default
        for name in [NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification] {
            observers.append(nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.lastActive = Date() }
            })
        }
        loop = Task { [weak self] in
            while !Task.isCancelled {
                self?.check()
                self?.autoInstallIfIdle()
                try? await Task.sleep(nanoseconds: 60_000_000_000)
            }
        }
    }

    func check() {
        guard Self.supported else { available = nil; return }
        switch AppUpdate.validate(info: AppUpdate.info(atApp: sourcePath),
                                  currentVersion: AppVersion.version, currentBuild: AppVersion.build) {
        case .success(let c): available = c
        case .failure: available = nil
        }
    }

    /// Background + untouched for 2 minutes + the build has been there unchanged for 2 minutes.
    func autoInstallIfIdle(now: Date = Date()) {
        guard let c = available else { candidateSince = nil; return }
        if candidateSince?.build != c.build { candidateSince = (c.build, now) }
        if NSApp.isActive { lastActive = now }
        guard autoInstall, !busy, lastFailure == nil, c.build != failedBuild,
              AppUpdate.shouldAutoInstall(appActive: NSApp.isActive, idleFor: now.timeIntervalSince(lastActive),
                                          candidateAge: now.timeIntervalSince(candidateSince?.at ?? now),
                                          delay: Self.idleDelay) else { return }
        install()
    }

    /// Copy → verify the copy → start update.sh → quit.
    func install() {
        guard Self.supported, let helper = Self.helper, !busy else { return }
        busy = true; error = nil
        let fm = FileManager.default
        let stage = fm.temporaryDirectory.appendingPathComponent("SunPulseUpdate-\(UUID().uuidString)", isDirectory: true)
        let staged = stage.appendingPathComponent("SunPulse.app")
        let source = sourcePath
        Task { [weak self] in
            // Copying a whole app bundle takes a moment: off the main thread, so the UI stays responsive.
            let copied: Result<Void, Error> = await Task.detached {
                Result {
                    try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: true)
                    try Updater.run("/usr/bin/ditto", [source, staged.path])
                }
            }.value
            self?.finishInstall(copied: copied, stage: stage, staged: staged, helper: helper)
        }
    }

    private func finishInstall(copied: Result<Void, Error>, stage: URL, staged: URL, helper: URL) {
        let fm = FileManager.default
        do {
            try copied.get()
            guard case .success = AppUpdate.validate(info: AppUpdate.info(atApp: staged.path),
                                                     currentVersion: AppVersion.version, currentBuild: AppVersion.build) else {
                throw UpdateError(L("update.err.invalid"))
            }
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/bin/sh")
            p.arguments = AppUpdate.scriptArguments(script: helper.path, pid: ProcessInfo.processInfo.processIdentifier,
                                                    staged: staged.path, destination: Bundle.main.bundleURL.path,
                                                    errorFile: Self.errorFile.path)
            p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
            try p.run()
            // The relaunch restores the window as it was (closed = menu bar only).
            UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: DockIcon.updateRelaunchKey)
            NSApp.terminate(nil)
        } catch {
            try? fm.removeItem(at: stage)
            self.error = String(format: L("update.err.failed"), (error as? UpdateError)?.message ?? error.localizedDescription)
            busy = false
        }
    }

    nonisolated private static func run(_ tool: String, _ args: [String]) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        try p.run()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { throw UpdateError(L("update.err.copy")) }
    }

    struct UpdateError: Error { let message: String; init(_ m: String) { message = m } }
}

/// Blue banner at the top of the window: a newer local build is ready.
struct UpdateBanner: View {
    @Environment(Updater.self) private var updater
    var body: some View {
        if let c = updater.available {
            HStack(spacing: 8) {
                Image(systemName: "arrow.down.circle.fill")
                Text(String(format: L("update.banner"), c.display)).font(.system(size: 13, weight: .semibold))
                Spacer()
                if let e = updater.error { Text(e).font(.caption).lineLimit(1) }
                Button(L("update.now")) { updater.install() }.disabled(updater.busy)
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 14).padding(.vertical, 8)
            .bannerBackground(Color(nsColor: NSColor(hex: 0x2F6FEB)))
            .accessibilityElement(children: .combine)
        } else if let f = updater.lastFailure {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                Text(String(format: L("update.lastFailed"), f)).font(.system(size: 12, weight: .medium)).lineLimit(2)
                Spacer()
                Button(L("action.dismiss")) { updater.lastFailure = nil }
            }
            .foregroundStyle(.black.opacity(0.85))
            .padding(.horizontal, 14).padding(.vertical, 8)
            .bannerBackground(Color.orange)
        }
    }
}

/// Settings › About: available version, "Check for Updates", source path.
struct UpdateSettingsRows: View {
    @Environment(Updater.self) private var updater
    var body: some View {
        @Bindable var updater = updater
        if Updater.supported {
            LabeledContent(L("update.available"), value: updater.available?.display ?? L("update.none"))
            HStack {
                Button(L("update.check")) { updater.check() }
                if updater.available != nil {
                    Button(L("update.now")) { updater.install() }.disabled(updater.busy)
                }
                if updater.busy { ProgressView().controlSize(.small) }
                Spacer()
            }
            TextField(L("update.source"), text: $updater.sourcePath).fieldRow(L("update.source"))
            Toggle(L("update.auto"), isOn: $updater.autoInstall)
            Text(L("update.auto.note")).font(.caption).foregroundStyle(T.text3)
            if let e = updater.error { Text(e).font(.caption).foregroundStyle(T.alert) }
        }
    }
}

/// Small hint in the menu bar popover.
struct UpdateHint: View {
    @Environment(Updater.self) private var updater
    var body: some View {
        if let c = updater.available {
            Button { updater.install() } label: {
                Label(String(format: L("update.hint"), c.display), systemImage: "arrow.down.circle.fill")
                    .font(.system(size: 11, weight: .medium)).foregroundStyle(Color(nsColor: NSColor(hex: 0x4E8DF5)))
            }
            .buttonStyle(.plain).disabled(updater.busy)
        }
    }
}
