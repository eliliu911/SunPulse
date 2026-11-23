import AppKit
import SwiftUI
import SunPulseClient

/// Watches a locally built SunPulse.app and installs it on request (blue banner, menu bar hint,
/// Settings › About). The swap itself runs in `Contents/Resources/update.sh` after the app quits.
@MainActor @Observable
final class Updater {
    static let sourceKey = "updateSourcePath"

    var available: AppUpdate.Candidate?
    var busy = false
    var error: String?
    /// Message left by a failed update.sh run, shown once after relaunch.
    var lastFailure: String?

    var sourcePath: String {
        didSet { UserDefaults.standard.set(sourcePath, forKey: Self.sourceKey); check() }
    }

    @ObservationIgnored private var loop: Task<Void, Never>?

    static var errorFile: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("SunPulse/update-error.txt")
    }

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
        sourcePath = UserDefaults.standard.string(forKey: Self.sourceKey) ?? AppUpdate.defaultSource
        if let text = try? String(contentsOf: Self.errorFile, encoding: .utf8) {
            lastFailure = text.trimmingCharacters(in: .whitespacesAndNewlines)
            try? FileManager.default.removeItem(at: Self.errorFile)
        }
    }

    func start() {
        guard loop == nil, Self.supported else { return }
        loop = Task { [weak self] in
            while !Task.isCancelled {
                self?.check()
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

    /// Copy → verify the copy → start update.sh → quit.
    func install() {
        guard Self.supported, let helper = Self.helper, !busy else { return }
        busy = true; error = nil
        let fm = FileManager.default
        let stage = fm.temporaryDirectory.appendingPathComponent("SunPulseUpdate-\(UUID().uuidString)", isDirectory: true)
        let staged = stage.appendingPathComponent("SunPulse.app")
        do {
            try fm.createDirectory(at: stage, withIntermediateDirectories: true)
            try run("/usr/bin/ditto", [sourcePath, staged.path])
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
            NSApp.terminate(nil)
        } catch {
            try? fm.removeItem(at: stage)
            self.error = String(format: L("update.err.failed"), (error as? UpdateError)?.message ?? error.localizedDescription)
            busy = false
        }
    }

    private func run(_ tool: String, _ args: [String]) throws {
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
            .background(Color(nsColor: NSColor(hex: 0x2F6FEB)))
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
            .background(Color.orange)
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
            TextField(L("update.source"), text: $updater.sourcePath).font(T.mono(11))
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
