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
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Button(L("device.test")) { Task { await test() } }
                    .disabled(busy || ConnectionTest.normalizedHost(host).isEmpty)
                if busy { ProgressView().controlSize(.small) }
                Spacer()
            }
            if let text {
                Text(text).font(.caption).foregroundStyle(ok ? T.export : T.alert).textSelection(.enabled)
            } else {
                Text(L("device.test.note")).font(.caption).foregroundStyle(T.text3)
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
        Section(L("settings.device")) {
            TextField(L("settings.pvsHost"), text: $host, prompt: Text(verbatim: "https://192.0.2.10")).font(T.mono(12))
            certificateRow
            TextField(L("device.username"), text: $username, prompt: Text(verbatim: SiteSettings.Defaults.username)).font(T.mono(12))
            PasswordRow()
            TestConnectionRow(host: host, username: effectiveUser, password: "", pinned: pin) { r in
                observedPin = r.certificateSHA256
                if let fp = r.certificateSHA256 { model.site.set(SiteSettings.Key.observedCertificateSHA256, fp) }
            }
            RatedPowerRow()
            Stepper(value: $live, in: 2...300, step: 1) { LabeledContent(L("device.poll.live"), value: "\(Int(live)) s") }
            Stepper(value: $device, in: 15...3600, step: 15) { LabeledContent(L("device.poll.devices"), value: "\(Int(device)) s") }
            Stepper(value: $gateway, in: 60...3600, step: 60) { LabeledContent(L("device.poll.gateway"), value: "\(Int(gateway)) s") }
            Stepper(value: $probeCap, in: 1...5) {
                LabeledContent(L("device.poll.probeCap"), value: String(format: L("device.poll.minutes"), probeCap))
            }
            .help(L("device.poll.probeCap.help"))
            TextField(L("device.apiPort"), value: $port, format: .number.grouping(.never)).font(T.mono(12))
            HStack {
                Text(saved ? L("device.saved") : L("device.note")).font(.caption).foregroundStyle(saved ? T.export : T.text3)
                Spacer()
                Button(L("action.save"), action: save).disabled(!changed || ConnectionTest.normalizedHost(host).isEmpty)
            }
        }
        .onAppear(perform: load)
    }

    /// Always visible under the address: pinned fingerprint (with 取消固定), or the observed one
    /// (with 固定证书), or a hint to run Test Connection when none has been seen yet.
    private var certificateRow: some View {
        let observed = observedPin ?? model.site.settings[SiteSettings.Key.observedCertificateSHA256]
        func short(_ fp: String) -> String { String(fp.prefix(16)) + "…" }
        return HStack(alignment: .firstTextBaseline) {
            Text(L("device.cert"))
            Spacer()
            if let pin {
                Text(String(format: L("device.pinned"), short(pin))).font(T.mono(11)).foregroundStyle(T.export)
                    .textSelection(.enabled).help(pin)
                Button(L("device.unpin")) { self.pin = nil; model.site.set(SiteSettings.Key.certificateSHA256, nil) }
            } else if let fp = observed {
                Text(String(format: L("device.cert.unpinned"), short(fp))).font(T.mono(11)).foregroundStyle(T.warn)
                    .textSelection(.enabled).help(fp)
                Button(L("device.pin")) { pin = fp; model.site.set(SiteSettings.Key.certificateSHA256, fp) }
            } else {
                Text(L("device.cert.unknown")).font(.caption).foregroundStyle(T.text3)
                Button(L("device.pin")) {}.disabled(true)
            }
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
        VStack(alignment: .leading, spacing: 4) {
            TextField(L("settings.ratedKW"), value: $model.ratedSetting, format: .number.precision(.fractionLength(0...3)),
                      prompt: Text(verbatim: SiteSettings.formatKW(model.ratedKW)))
            Text(model.ratedIsEstimate
                 ? String(format: L("settings.ratedKW.estimate"), SiteSettings.formatKW(model.ratedKW))
                 : L("settings.ratedKW.note"))
                .font(.caption).foregroundStyle(model.ratedIsEstimate ? T.warn : T.text3)
        }
    }
}
