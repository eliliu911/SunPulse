import SwiftUI
import SunPulseKit

/// The bundled CHANGELOG.md (copied into Contents/Resources by make-app.sh).
enum WhatsNew {
    static let entries: [ChangelogEntry] = {
        guard let url = Bundle.main.url(forResource: "CHANGELOG", withExtension: "md"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        return Changelog.parse(text)
    }()

    static let seenKey = "whatsNew.seenVersion"

    /// Version to announce once after an update: the running version when it differs from the one
    /// seen last. A first launch of this feature on an existing install counts as an update.
    @MainActor static func pending(existingInstall: Bool, defaults: UserDefaults = .standard) -> String? {
        let current = AppVersion.version
        guard let seen = defaults.string(forKey: seenKey) else {
            if !existingInstall { defaults.set(current, forKey: seenKey) }
            return existingInstall ? current : nil
        }
        return seen == current ? nil : current
    }

    static func markSeen(_ defaults: UserDefaults = .standard) { defaults.set(AppVersion.version, forKey: seenKey) }
}

/// Settings › About › 更新内容: the latest few versions with date and bullets.
struct WhatsNewRows: View {
    var limit = 3
    var body: some View {
        if !WhatsNew.entries.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text(L("whatsNew.title")).font(.system(size: 12, weight: .semibold))
                ForEach(WhatsNew.entries.prefix(limit)) { e in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(e.version).font(T.mono(12, .semibold))
                            Text(e.date).font(T.mono(11)).foregroundStyle(T.text3)
                            if e.version == AppVersion.version {
                                Text(L("whatsNew.current")).font(.system(size: 10, weight: .medium))
                                    .padding(.horizontal, 5).padding(.vertical, 1)
                                    .background(Capsule().fill(T.home.opacity(0.18))).foregroundStyle(T.home)
                            }
                        }
                        ForEach(Array(e.bullets(english: uiIsEnglish).enumerated()), id: \.offset) { _, b in
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                Text("•").foregroundStyle(T.text3)
                                Text(b).font(.system(size: 12)).foregroundStyle(T.text2).fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                }
            }
            .padding(.vertical, 4)
        }
    }
}

/// One-time note after an update: "已更新到 0.5.0 · 查看更新内容".
struct UpdatedBanner: View {
    @Environment(AppModel.self) private var model
    @State private var version: String?

    var body: some View {
        Group {
            if let version, !ScreenshotDemo.isOn {
                HStack(spacing: 8) {
                    Image(systemName: "sparkles")
                    Text(String(format: L("whatsNew.banner"), version)).font(.system(size: 12, weight: .semibold))
                    Button(L("whatsNew.view")) {
                        model.section = .settings
                        model.scrollToAbout = true
                        dismiss()
                    }
                    .buttonStyle(.link).foregroundStyle(.white)
                    Spacer()
                    Button { dismiss() } label: { Image(systemName: "xmark") }
                        .buttonStyle(.borderless).foregroundStyle(.white.opacity(0.85)).help(L("action.dismiss"))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 14).padding(.vertical, 6)
                .bannerBackground(T.home)
            } else {
                // Zero-height placeholder: an empty Group has no view, so onAppear would never run.
                Color.clear.frame(height: 0)
            }
        }
        .onAppear {
            guard version == nil else { return }
            version = WhatsNew.pending(existingInstall: model.site.settings.host != nil)
        }
    }

    private func dismiss() { WhatsNew.markSeen(); version = nil }
}
