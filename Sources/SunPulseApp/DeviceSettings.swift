import SwiftUI
import SunPulseKit
import SunPulseStore

/// Read-only connection test: log in, read /sys/info once, log out. Nothing is stored except what
/// the caller saves; the password is only held for the request.
enum ConnectionTest {
    struct Result: Equatable {
        var model: String?
        var firmware: String?
        var serialMasked: String?
        var certificateSHA256: String?
    }

    static func normalizedHost(_ raw: String) -> String {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return "" }
        return t.contains("://") ? t : "https://" + t
    }

    static func mask(_ s: String) -> String { s.count <= 4 ? s : String(repeating: "•", count: s.count - 4) + s.suffix(4) }

    static func run(host: String, username: String, password: String, pinned: String?) async throws -> Result {
        guard let url = URL(string: normalizedHost(host)), url.scheme == "https" else { throw PVSError.unexpectedFormat("https address required") }
        let client = PVSClient(configuration: PVSConfiguration(baseURL: url, username: username, password: password,
                                                               pinnedCertificateSHA256: pinned, timeout: 15))
        try await client.login()
        defer { Task { await client.logout() } }
        let info = try await client.vars(match: PVSClient.matchInfo)
        func str(_ k: String) -> String? { (info["/sys/info/" + k] as? String).flatMap { $0.isEmpty ? nil : $0 } }
        return Result(model: str("model"), firmware: str("sw_rev") ?? str("fwrev"),
                      serialMasked: str("serialnum").map(mask), certificateSHA256: await client.observedCertificateSHA256)
    }
}

/// "Test connection" button + result line, shared by onboarding and Settings › Device.
struct TestConnectionRow: View {
    var host: String
    var username: String
    /// Password typed but not saved yet; empty = use the saved one.
    var password: String
    var pinned: String?
    var onResult: (ConnectionTest.Result) -> Void = { _ in }
    @State private var busy = false
    @State private var text: String?
    @State private var ok = false

    var body: some View {
        LabeledContent {
            HStack(spacing: 8) {
                if busy { ProgressView().controlSize(.small) }
                Button(L("device.test")) { Task { await test() } }
                    .nativeButton()
                    .disabled(busy || ConnectionTest.normalizedHost(host).isEmpty)
            }
        } label: {
            Text(L("device.test.title"))
            if let text {
                Text(text).foregroundStyle(ok ? T.export : T.alert).textSelection(.enabled)
            } else {
                Text(L("device.test.note"))
            }
        }
    }

    private func test() async {
        busy = true; defer { busy = false }
        let pw = password.isEmpty ? ((try? PasswordFile.store().read()) ?? nil) ?? "" : password
        guard !pw.isEmpty else { ok = false; text = L("device.test.noPassword"); return }
        do {
            let r = try await ConnectionTest.run(host: host, username: username, password: pw, pinned: pinned)
            ok = true
            text = String(format: L("device.test.ok"), r.model ?? "PVS", r.firmware ?? "—", r.serialMasked ?? "—")
            onResult(r)
        } catch let e as PVSError {
            ok = false
            if case .authenticationFailed = e { text = L("device.test.auth") } else { text = String(format: L("device.test.failed"), "\(e)") }
        } catch {
            ok = false
            text = String(format: L("device.test.failed"), (error as NSError).localizedDescription)
        }
    }
}

/// Settings › Device: everything site-specific, stored in the database (password in its 0600 file).
struct DeviceSettingsSection: View {
    @Environment(AppModel.self) private var model
    @Environment(ServiceController.self) private var service
    @State private var host = ""
    @State private var username = ""
    @State private var live = SiteSettings.Defaults.liveInterval
    @State private var device = SiteSettings.Defaults.deviceInterval
    @State private var gateway = SiteSettings.Defaults.gatewayInterval
    @State private var probeCap = SiteSettings.Defaults.probeCapMinutes
    @State private var port = SiteSettings.Defaults.apiPort
    @State private var pin: String?
    @State private var observedPin: String?
    @State private var saved = false

    var body: some View {
        @Bindable var model = model
        Section {
            TextField(L("settings.pvsHost"), text: $host, prompt: Text(verbatim: "https://192.0.2.10"))
                .multilineTextAlignment(.trailing).fieldRow(L("settings.pvsHost"))
            TextField(L("device.username"), text: $username, prompt: Text(verbatim: SiteSettings.Defaults.username))
                .multilineTextAlignment(.trailing).fieldRow(L("device.username"))
            PasswordRow()
            certificateRow
            TestConnectionRow(host: host, username: effectiveUser, password: "", pinned: pin) { r in
                observedPin = r.certificateSHA256
                if let fp = r.certificateSHA256 { model.site.set(SiteSettings.Key.observedCertificateSHA256, fp) }
            }
            RatedPowerRow()
        } header: {
            Text(L("settings.device"))
        }
        Section {
            Picker(L("device.poll.live"), selection: $live) { seconds(SiteSettings.Limits.liveOptions, live) }
                .borderlessMenu().formRow(L("device.poll.live"))
            Picker(L("device.poll.devices"), selection: $device) { seconds(SiteSettings.Limits.deviceOptions, device) }
                .borderlessMenu().formRow(L("device.poll.devices"))
                .help(L("device.poll.devices.help"))
            LabeledContent(L("device.poll.gateway")) {
                Text(Self.duration(gateway)).foregroundStyle(.secondary)
            }
            .help(L("device.poll.gateway.help"))
            Picker(L("device.poll.probeCap"), selection: $probeCap) {
                ForEach(SiteSettings.Limits.probeCapMinutes, id: \.self) { Text(String(format: L("device.poll.minutes"), $0)).tag($0) }
            }
            .borderlessMenu().formRow(L("device.poll.probeCap"))
            .help(L("device.poll.probeCap.help"))
            TextField(L("device.apiPort"), value: $port, format: .number.grouping(.never))
                .multilineTextAlignment(.trailing).fieldRow(L("device.apiPort"))
        } header: {
            Text(L("device.poll.section"))
        } footer: {
            HStack(alignment: .firstTextBaseline) {
                Text(saved ? L("device.saved") : L("device.note"))
                    .foregroundStyle(saved ? AnyShapeStyle(T.export) : AnyShapeStyle(.secondary))
                Spacer()
                Button(L("action.save"), action: save)
                    .nativeButton(prominent: true)
                    .disabled(!changed || ConnectionTest.normalizedHost(host).isEmpty)
            }
        }
        .onAppear(perform: load)
    }

    /// Menu choices in seconds; a stored value outside the list stays selectable.
    @ViewBuilder func seconds(_ options: [Double], _ current: Double) -> some View {
        let all = (options.contains(current) ? options : (options + [current]).sorted())
        ForEach(all, id: \.self) { v in Text(Self.duration(v)).tag(v) }
    }

    static func duration(_ s: Double) -> String {
        if s >= 3600 && s.truncatingRemainder(dividingBy: 3600) == 0 { return String(format: L("device.poll.hours"), Int(s / 3600)) }
        return s < 60 || s.truncatingRemainder(dividingBy: 60) != 0 ? String(format: L("device.poll.seconds"), Int(s))
            : String(format: L("device.poll.minutes"), Int(s / 60))
    }

    /// Always visible under the address: pinned fingerprint (with 取消固定), or the observed one
    /// (with 固定证书), or a hint to run Test Connection when none has been seen yet.
    private var certificateRow: some View {
        let observed = observedPin ?? model.site.settings[SiteSettings.Key.observedCertificateSHA256]
        func short(_ fp: String) -> String { String(fp.prefix(16)) + "…" }
        return LabeledContent(L("device.cert")) {
            HStack(spacing: 8) {
                if let pin {
                    Text(String(format: L("device.pinned"), short(pin))).foregroundStyle(.secondary).help(pin)
                    Button(L("device.unpin")) { self.pin = nil; model.site.set(SiteSettings.Key.certificateSHA256, nil) }
                        .nativeButton()
                } else if let fp = observed {
                    Text(String(format: L("device.cert.unpinned"), short(fp))).foregroundStyle(T.warn).help(fp)
                    Button(L("device.pin")) { pin = fp; model.site.set(SiteSettings.Key.certificateSHA256, fp) }
                        .nativeButton()
                } else {
                    Text(L("device.cert.unknown")).foregroundStyle(.secondary)
                }
            }
            .monospacedDigit()
        }
    }

    private var effectiveUser: String { username.isEmpty ? SiteSettings.Defaults.username : username }

    private var changed: Bool {
        let s = model.site.settings
        return ConnectionTest.normalizedHost(host) != (s.host ?? "") || effectiveUser != s.username ||
            live != s.liveInterval || device != s.deviceInterval || gateway != s.gatewayInterval || port != s.apiPort ||
            probeCap != s.probeCapMinutes
    }

    private func load() {
        let s = model.site.settings
        host = s.host ?? ""; username = s[SiteSettings.Key.username] ?? ""
        live = s.liveInterval; device = s.deviceInterval; gateway = s.gatewayInterval; port = s.apiPort
        probeCap = s.probeCapMinutes
        pin = s[SiteSettings.Key.certificateSHA256]
    }

    private func save() {
        typealias K = SiteSettings.Key
        let wasConfigured = model.site.settings.isConfigured
        model.site.set([K.host: ConnectionTest.normalizedHost(host),
                        K.username: username.isEmpty ? nil : username,
                        K.liveInterval: SiteSettings.text(live), K.deviceInterval: SiteSettings.text(device),
                        K.gatewayInterval: SiteSettings.text(gateway),
                        K.probeCapMinutes: probeCap == SiteSettings.Defaults.probeCapMinutes ? nil : String(probeCap),
                        K.apiPort: (1024...65535).contains(port) ? String(port) : nil])
        #if !(DEBUG || SUNPULSE_DEV)
        model.apiAddress = "http://127.0.0.1:\(model.site.settings.apiPort)"
        #endif
        saved = true
        // A running sunpulsed reloads (or restarts itself) on its own; start it if it was waiting.
        if !wasConfigured && model.site.settings.isConfigured { Task { await service.restart() } }
    }
}

/// Rated power: typed value (3 decimals) or, when empty, an estimate from the highest PV seen.
struct RatedPowerRow: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        @Bindable var model = model
        LabeledContent {
            TextField("", value: $model.ratedSetting, format: .number.precision(.fractionLength(0...3)),
                      prompt: Text(verbatim: SiteSettings.formatKW(model.ratedKW)))
                .labelsHidden().multilineTextAlignment(.trailing).textFieldStyle(.sunPulse).frame(maxWidth: .infinity)
        } label: {
            Text(L("settings.ratedKW"))
            Text(model.ratedIsEstimate
                 ? String(format: L("settings.ratedKW.estimate"), SiteSettings.formatKW(model.ratedKW))
                 : L("settings.ratedKW.note"))
                .foregroundStyle(model.ratedIsEstimate ? AnyShapeStyle(T.warn) : AnyShapeStyle(T.text2))
        }
    }
}
