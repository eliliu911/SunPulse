import SwiftUI
import SunPulseKit

/// Settings › Connection: the device password (write-only: the saved value is never shown).
struct PasswordRow: View {
    @Environment(AppModel.self) private var model
    @Environment(ServiceController.self) private var service
    @State private var password = ""
    @State private var saved = false
    @State private var error: String?
    @FocusState private var focused: Bool

    var body: some View {
        LabeledContent {
            HStack(spacing: 8) {
                SecureField("", text: $password,
                            prompt: Text(service.hasPasswordFile ? L("settings.password.saved") : L("settings.password.none")))
                    .labelsHidden().textFieldStyle(.sunPulse).multilineTextAlignment(.trailing).frame(maxWidth: .infinity)
                    .focused($focused)
                    .onSubmit(save)
                Button(L("action.save"), action: save).nativeButton().disabled(password.isEmpty)
            }
        } label: {
            Text(L("settings.password"))
            Text(error ?? (saved ? L("settings.password.savedNow") : L("settings.password.note")))
                .foregroundStyle(error != nil ? AnyShapeStyle(T.alert) : saved ? AnyShapeStyle(T.export) : AnyShapeStyle(T.text2))
        }
        .onAppear { if model.focusPassword { focused = true; model.focusPassword = false } }
        .onChange(of: model.focusPassword) { _, f in if f { focused = true; model.focusPassword = false } }
    }

    private func save() {
        guard !password.isEmpty else { return }
        let value = password
        password = "" // do not keep it in the view
        Task {
            do {
                try await service.savePassword(value)
                model.site.set(SiteSettings.Key.passwordSet, "1") // the database only records that one is set
                saved = true; error = nil
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                await model.refreshAll()
            } catch { self.error = error.localizedDescription }
        }
    }
}

/// Settings › Background service: status, start / stop / restart, run at login, logs.
struct ServiceSettingsSection: View {
    @Environment(AppModel.self) private var model
    @Environment(ServiceController.self) private var service

    var body: some View {
        Section(L("settings.service")) {
            HStack(spacing: 8) {
                Circle().fill(dotColor).frame(width: 8, height: 8)
                Text(stateText).font(.system(size: 13, weight: .medium))
                Spacer()
                if service.busy { ProgressView().controlSize(.small) }
            }
            if let detail = detailText { Text(detail).font(T.mono(11)).foregroundStyle(T.text2).textSelection(.enabled) }
            if case .stopped(let code) = service.state, let code, code != 0 {
                let tail = service.errorTail()
                if !tail.isEmpty {
                    Text(tail).font(T.mono(10)).foregroundStyle(T.text3).textSelection(.enabled).lineLimit(6)
                }
            }
            if service.needsApproval {
                HStack {
                    Text(L("service.approval")).font(.caption).foregroundStyle(T.warn)
                    Spacer()
                    Button(L("service.openLoginItems")) { service.openLoginItemsSettings() }
                }
            }
            if let note = service.fallbackNote { Text(note).font(.caption).foregroundStyle(T.warn) }
            if let err = service.lastError { Text(err).font(.caption).foregroundStyle(T.alert).textSelection(.enabled) }
            if let m = model.status?.maintenance {
                Text(String(format: L("service.maintenanceFailed"), m)).font(.caption).foregroundStyle(T.warn).textSelection(.enabled)
            }
            HStack {
                Button(service.needsRepair ? L("service.repair") : L("service.start")) {
                    Task { await service.start(); await model.refreshAll() }
                }
                .disabled(isRunning || service.busy || service.helperURL == nil)
                Button(L("service.stop")) { Task { await service.stop(); await model.refreshAll() } }
                    .disabled(!isLoaded || service.busy)
                Button(L("service.restart")) { Task { await service.restart(); await model.refreshAll() } }
                    .disabled(service.busy || service.helperURL == nil)
                Spacer()
                Button(L("service.openLog")) { service.openLog() }
            }
            InventoryRow(enabled: isRunning)
            Toggle(L("service.autoStart"), isOn: Binding(get: { service.autoStart },
                                                         set: { v in Task { await service.setAutoStart(v) } }))
                .disabled(service.helperURL == nil || service.busy)
            Text(L("service.autoStart.note")).font(.caption).foregroundStyle(T.text3)
        }
        .task {
            // Poll while Settings is visible.
            while !Task.isCancelled {
                await service.refresh()
                try? await Task.sleep(nanoseconds: 3_000_000_000)
            }
        }
    }

    private var isRunning: Bool { if case .running = service.state { true } else { false } }
    private var isLoaded: Bool {
        switch service.state { case .running, .stopped: true; default: false }
    }

    private var stateText: String {
        switch service.state {
        case .unknown: "…"
        case .unavailable: L("service.state.unavailable")
        case .notLoaded: service.needsApproval ? L("service.state.needsApproval") : L("service.state.notLoaded")
        case .running: L("service.state.running")
        case .stopped(let code):
            code == nil || code == 0 ? (service.hasPasswordFile ? L("service.state.stopped") : L("service.state.waiting"))
                : code == ServiceController.exConfig ? L("service.state.exConfig")
                : String(format: L("service.state.failed"), Int(code!))
        }
    }

    private var detailText: String? {
        guard case .running(let pid) = service.state else {
            return service.mode.map { String(format: L("service.mode"), $0 == .smAppService ? L("service.mode.sm") : L("service.mode.agent")) }
        }
        var parts = ["pid \(pid)"]
        if let v = model.status?.version { parts.append("v" + v) }
        if let started = model.status?.startedAt {
            let up = Date().timeIntervalSince1970 - Double(started)
            let f = DateComponentsFormatter(); f.allowedUnits = up >= 3600 ? [.day, .hour, .minute] : [.minute, .second]
            f.unitsStyle = .abbreviated
            if let s = f.string(from: max(0, up)) { parts.append(String(format: L("service.uptime"), s)) }
        }
        if let m = service.mode { parts.append(String(format: L("service.mode"), m == .smAppService ? L("service.mode.sm") : L("service.mode.agent"))) }
        return parts.joined(separator: " · ")
    }

    private var dotColor: Color {
        switch service.state {
        case .running: T.export
        case .stopped(let c) where c != nil && c != 0: T.alert
        case .stopped, .notLoaded: T.warn
        default: T.idle
        }
    }
}

/// 诊断：读取设备清单 — asks sunpulsed for a read-only device-list check (saved as inventory.json).
struct InventoryRow: View {
    @Environment(AppModel.self) private var model
    let enabled: Bool
    @State private var running = false
    @State private var result: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Button(L("service.inventory")) { Task { await run() } }.disabled(!enabled || running)
                if running { ProgressView().controlSize(.small) }
                Spacer()
                if result != nil {
                    Button(L("service.inventory.show")) {
                        NSWorkspace.shared.activateFileViewerSelecting([InventoryFile.url])
                    }
                }
            }
            Text(result ?? L("service.inventory.note")).font(.caption).foregroundStyle(T.text3).textSelection(.enabled)
        }
    }

    private func run() async {
        running = true
        defer { running = false }
        do {
            let r = try await model.client().inventory()
            result = String(format: L("service.inventory.done"), r.verdict)
        } catch {
            result = String(format: L("service.inventory.failed"), "\(error)")
        }
    }
}

enum InventoryFile {
    static var url: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("SunPulse/inventory.json")
    }
}
