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

        let config: DaemonConfig
        do { config = try DaemonConfig.load(from: configURL) } catch {
            throw DaemonError("缺少网关地址：请在 SunPulse 设置里填写 PVS 地址 / missing gateway address: set it in SunPulse Settings " +
                              "(cannot read \(configURL.path): \(error))", notConfigured: true)
        }
        guard let base = URL(string: config.host), base.scheme == "https" else {
            throw DaemonError("config host must be an https URL, got \(config.host)")
        }
        guard let password = Secrets.pvsPassword() else {
            throw DaemonError("缺少设备密码：请在 SunPulse 设置里填写 / missing device password: enter it in SunPulse Settings",
                              notConfigured: true)
        }
        let token = try Secrets.apiToken()
        if PortCheck.inUse(host: config.apiHost, port: config.apiPort) {
            throw DaemonError("端口 \(config.apiPort) 已被占用 / port \(config.apiPort) on \(config.apiHost) is already in use. " +
                              "Stop the other process (lsof -nP -iTCP:\(config.apiPort) -sTCP:LISTEN) or set apiPort in config.json.")
        }

        let db = try SunPulseDatabase(path: config.resolvedDatabasePath, timeZone: config.resolvedTimeZone)
        let client = PVSClient(configuration: PVSConfiguration(
            baseURL: base, username: config.username, password: password,
            pinnedCertificateSHA256: config.certificateSHA256, timeout: config.requestTimeout))
        await client.setReloginHandler { [logger] reason in
            logger.notice("gateway rejected a request (\(reason)); logged in again and rebuilt the cache")
        }
        let collector = Collector(source: client, db: db, config: config)

        let app = Application(
            router: SunPulseAPI.router(db: db, collector: collector, token: token,
                                      inventory: InventoryProbe(client: client, config: config)),
            configuration: .init(address: .hostname(config.apiHost, port: config.apiPort), serverName: "sunpulsed"),
            logger: logger)

        logger.info("sunpulsed \(SunPulseVersion.version); database \(config.resolvedDatabasePath); API http://\(config.apiHost):\(config.apiPort)/api/v1 (token in \(TokenFile.defaultURL.path))")
        let collecting = Task { await collector.run() }
        let fingerprint = Task {
            try? await Task.sleep(nanoseconds: 15_000_000_000)
            if config.certificateSHA256 == nil, let fp = await client.observedCertificateSHA256 {
                logger.notice("gateway certificate SHA-256 \(fp); add it to config.json as certificateSHA256 to pin it")
            }
        }
        defer { collecting.cancel(); fingerprint.cancel() }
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
