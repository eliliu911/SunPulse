import Foundation
import Hummingbird
import Logging
import SunPulseKit
import SunPulseStore

/// Wires config, secrets, database, collector and API together.
public enum Daemon {
    public static func run(configURL: URL = DaemonConfig.defaultURL) async throws {
        var logger = Logger(label: "sunpulsed")
        logger.logLevel = .info

        // config.json is only a bootstrap file now (database path); site settings live in the database.
        let bootstrap = FileManager.default.fileExists(atPath: configURL.path) ? try? DaemonConfig.load(from: configURL) : nil
        let dbPath = bootstrap?.resolvedDatabasePath ?? DaemonConfig(host: "").resolvedDatabasePath
        var opened = try SunPulseDatabase(path: dbPath, timeZone: bootstrap?.resolvedTimeZone ?? .current)
        try SettingsImport.importConfigOnce(db: opened, configURL: configURL)
        _ = try? opened.importSiteSeed(from: configURL.deletingLastPathComponent().appendingPathComponent(SiteSeed.fileName))
        let password = Secrets.pvsPassword()
        let token = try Secrets.apiToken()
        try opened.setSettings([SiteSettings.Key.passwordSet: password == nil ? "0" : "1", SiteSettings.Key.tokenSet: "1"])
        let settings = SiteSettings(try opened.settings())
        let config = DaemonConfig.effective(bootstrap: bootstrap, settings: settings,
                                            observedMaxKW: try? opened.maxPVKW(since: Date().addingTimeInterval(-90 * 86_400)))
        if config.resolvedTimeZone != opened.timeZone {
            opened = try SunPulseDatabase(path: dbPath, timeZone: config.resolvedTimeZone)
        }
        guard !config.host.isEmpty else {
            throw DaemonError("缺少网关地址：请在 SunPulse 里完成设备设置 / missing gateway address: finish device setup in SunPulse",
                              notConfigured: true)
        }
        guard let base = URL(string: config.host.contains("://") ? config.host : "https://" + config.host),
              base.scheme == "https" else {
            throw DaemonError("gateway address must be https, got \(config.host)")
        }
        guard let password else {
            throw DaemonError("缺少设备密码：请在 SunPulse 设置里填写 / missing device password: enter it in SunPulse Settings",
                              notConfigured: true)
        }
        if PortCheck.inUse(host: config.apiHost, port: config.apiPort) {
            throw DaemonError("端口 \(config.apiPort) 已被占用 / port \(config.apiPort) on \(config.apiHost) is already in use. " +
                              "Stop the other process or choose another API port in SunPulse Settings.")
        }
        let db = opened

        let client = PVSClient(configuration: PVSConfiguration(
            baseURL: base, username: config.username, password: password,
            pinnedCertificateSHA256: config.certificateSHA256, timeout: config.requestTimeout))
        await client.setReloginHandler { [logger] reason in
            logger.notice("gateway rejected a request (\(reason)); logged in again and rebuilt the cache")
        }
        let collector = Collector(source: client, db: db, config: config)
        await collector.setLinkLogger { [logger] message in logger.notice("\(message)") }

        let app = Application(
            router: SunPulseAPI.router(db: db, collector: collector, token: token,
                                      inventory: InventoryProbe(client: client, config: config)),
            configuration: .init(address: .hostname(config.apiHost, port: config.apiPort), serverName: "sunpulsed"),
            logger: logger)

        logger.info("sunpulsed \(SunPulseVersion.version); database \(config.resolvedDatabasePath); API http://\(config.apiHost):\(config.apiPort)/api/v1 (token in \(TokenFile.defaultURL.path))")
        let collecting = Task { await collector.run() }
        // Unpinned: record the certificate the gateway serves so Settings › Device can offer to pin
        // it (a certificate hash, not a secret). Checked every minute, not once, so a gateway that
        // is offline when sunpulsed starts is still recorded once it answers, and a changed
        // certificate replaces the recorded one.
        let fingerprint = Task {
            guard config.certificateSHA256 == nil else { return }
            var logged: String?
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: logged == nil ? 15_000_000_000 : 60_000_000_000)
                guard let fp = await client.observedCertificateSHA256 else { continue }
                if fp != logged {
                    logger.notice("gateway certificate SHA-256 \(fp) (pin it in SunPulse Settings › Device)")
                    logged = fp
                }
                let key = SiteSettings.Key.observedCertificateSHA256
                if let stored = try? db.settings()[key], stored == fp { continue }
                try? db.setSettings([key: fp])
            }
        }
        // Settings changes from the app: reload in place; a new address / account / port restarts the
        // process (exit 75; launchd's KeepAlive starts it again within ~10 s).
        let watcher = Task { [config] in
            var revision = (try? db.settingsRevision()) ?? 0
            var current = config
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                guard let snap = try? db.settingsSnapshot(), snap.revision != revision else { continue }
                revision = snap.revision
                let s = SiteSettings(snap.values)
                let next = DaemonConfig.effective(bootstrap: bootstrap, settings: s,
                                                  observedMaxKW: try? db.maxPVKW(since: Date().addingTimeInterval(-90 * 86_400)))
                let passwordNow = Secrets.pvsPassword()
                if next.needsRestart(comparedTo: current) || passwordNow != password {
                    logger.notice("settings changed (device / account / port); restarting to apply")
                    exit(75)
                }
                if next != current {
                    await collector.update(config: next)
                    logger.info("settings reloaded")
                    current = next
                }
            }
        }
        defer { collecting.cancel(); fingerprint.cancel(); watcher.cancel() }
        try await app.runService()
        await client.logout()
    }
}

public struct DaemonError: Error, CustomStringConvertible {
    public let description: String
    /// Waiting for the user (password / address): exit 0 so launchd does not restart in a loop.
    public let notConfigured: Bool
    public init(_ d: String, notConfigured: Bool = false) { description = d; self.notConfigured = notConfigured }
}
