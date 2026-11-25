import SwiftUI
import SunPulseKit

/// First run: shown while no gateway address or no password is set. Nothing site-specific is
/// built in, so this is where a new user's system is described.
struct OnboardingView: View {
    @Environment(AppModel.self) private var model
    @Environment(ServiceController.self) private var service
    @Environment(\.dismiss) private var dismiss
    @State private var host = ""
    @State private var username = ""
    @State private var password = ""
    @State private var tested: ConnectionTest.Result?
    @State private var saving = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                Text(L("onboarding.title")).font(.system(size: 20, weight: .semibold))
                Text(L("onboarding.subtitle")).font(.callout).foregroundStyle(T.text2)
            }
            .padding([.horizontal, .top], 20)
            Form {
                Section(L("onboarding.step.device")) {
                    TextField(L("settings.pvsHost"), text: $host, prompt: Text(verbatim: "https://192.0.2.10"))
                        .multilineTextAlignment(.trailing).formRow(L("settings.pvsHost"), width: 250)
                    TextField(L("device.username"), text: $username, prompt: Text(verbatim: SiteSettings.Defaults.username))
                        .multilineTextAlignment(.trailing).formRow(L("device.username"), width: 250)
                    SecureField(L("settings.password"), text: $password, prompt: Text(L("onboarding.password.prompt")))
                        .formRow(L("settings.password"), width: 250)
                    TestConnectionRow(host: host, username: user, password: password, pinned: nil) { tested = $0 }
                }
                Section(L("onboarding.step.system")) {
                    RatedPowerRow()
                }
                LocationSettingsSection()
                Section { } footer: { Text(L("onboarding.location.optional")) }
            }
            .sunPulseForm()
            HStack {
                if let error { Text(error).font(.caption).foregroundStyle(T.alert) }
                Spacer()
                Button(L("onboarding.later")) { dismiss() }.nativeButton()
                Button(L("onboarding.finish")) { Task { await finish() } }.nativeButton(prominent: true)
                    .keyboardShortcut(.defaultAction)
                    .disabled(saving || ConnectionTest.normalizedHost(host).isEmpty || (password.isEmpty && !service.hasPasswordFile))
            }
            .padding(20)
        }
        .frame(width: 620, height: 640)
        .onAppear {
            host = model.site.settings.host ?? ""
            username = model.site.settings[SiteSettings.Key.username] ?? ""
        }
    }

    private var user: String { username.isEmpty ? SiteSettings.Defaults.username : username }

    private func finish() async {
        saving = true; defer { saving = false }
        typealias K = SiteSettings.Key
        var changes: [String: String?] = [K.host: ConnectionTest.normalizedHost(host), K.username: username.isEmpty ? nil : username]
        if let fp = tested?.certificateSHA256 { changes[K.certificateSHA256] = fp } // pin what the test saw
        model.site.set(changes)
        do {
            if !password.isEmpty {
                let pw = password
                password = ""
                try await service.savePassword(pw) // 0600 file, then (re)start sunpulsed
                model.site.set(K.passwordSet, "1")
            } else {
                await service.restart()
            }
            model.reloadSite(force: true)
            dismiss()
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            await model.refreshAll()
        } catch {
            self.error = error.localizedDescription
        }
    }
}
