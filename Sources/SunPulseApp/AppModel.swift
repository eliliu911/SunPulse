import Foundation
import Observation
import SunPulseClient
import SunPulseKit

@MainActor @Observable
final class AppModel {
    enum Connection: Equatable { case connecting, online, gatewayOffline, daemonStopped, noToken, unauthorized }

    var connection: Connection = .connecting
    var status: APIStatus?
    var live: APILive?
    var meters: [APIMeter] = []
    var inverters: [APIInverter] = []
    var gateway: APIGateway?
    var alerts: [APIAlert] = []
    var today: APIEnergy?
    var todayPower: [APIPowerPoint] = []
    var lastUpdate: Date?

    // Settings (UserDefaults)
    var apiAddress: String { didSet { defaults.set(apiAddress, forKey: "apiAddress"); token = nil } }
    var ratedKW: Double { didSet { defaults.set(ratedKW, forKey: "ratedKW") } }
    var refreshSeconds: Double { didSet { defaults.set(refreshSeconds, forKey: "refreshSeconds"); restart() } }

    @ObservationIgnored private let defaults = UserDefaults.standard
    @ObservationIgnored private var token: String?
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var lastSlow = Date.distantPast

    init() {
        apiAddress = defaults.string(forKey: "apiAddress") ?? "http://127.0.0.1:8787"
        ratedKW = defaults.object(forKey: "ratedKW") as? Double ?? 6.0
        refreshSeconds = defaults.object(forKey: "refreshSeconds") as? Double ?? 10
    }

    var unresolvedAlerts: Int { alerts.filter { $0.resolvedAt == nil }.count }

    func start() {
        guard loop == nil else { return }
        loop = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.refreshFast()
                if Date().timeIntervalSince(self.lastSlow) >= 60 { await self.refreshSlow() }
                try? await Task.sleep(nanoseconds: UInt64(max(2, self.refreshSeconds) * 1e9))
            }
        }
    }

    func restart() { loop?.cancel(); loop = nil; start() }

    func client() -> SunPulseAPIClient {
        if token == nil { token = try? TokenFile().read() }
        return SunPulseAPIClient(baseURL: URL(string: apiAddress) ?? URL(string: "http://127.0.0.1:8787")!, token: token)
    }

    func refreshFast() async {
        let c = client()
        do {
            status = try await c.status()
            live = try await c.live()
            lastUpdate = Date()
            connection = (status?.online ?? false) ? .online : .gatewayOffline
        } catch let e as APIClientError {
            switch e {
            case .missingToken: connection = .noToken
            case .unauthorized: connection = .unauthorized; token = nil
            default: connection = .daemonStopped
            }
        } catch { connection = .daemonStopped }
    }

    func refreshSlow() async {
        guard connection == .online || connection == .gatewayOffline else { return }
        lastSlow = Date()
        let c = client()
        let now = Date()
        let day = LocalDay.string(now)
        today = (try? await c.energy(period: "day", from: day))?.first { $0.period == day }
            ?? APIEnergy(period: day, pvKWh: 0, importedKWh: 0, exportedKWh: 0, loadKWh: 0)
        todayPower = (try? await c.power(from: LocalDay.start(now), to: now.addingTimeInterval(60), step: 300)) ?? todayPower
        inverters = (try? await c.inverters()) ?? inverters
        meters = (try? await c.meters()) ?? meters
        gateway = (try? await c.gateway()) ?? gateway
        alerts = (try? await c.alerts()) ?? alerts
    }

    func history(_ period: String) async -> [APIEnergy] {
        let cal = Calendar.current
        let now = Date()
        let from: String? = switch period {
        case "day": LocalDay.string(cal.date(byAdding: .day, value: -30, to: now)!)
        case "month": LocalDay.string(cal.date(byAdding: .month, value: -11,
                                               to: cal.date(from: cal.dateComponents([.year, .month], from: now))!)!)
        default: nil
        }
        return (try? await client().energy(period: period, from: from)) ?? []
    }

    func alertMessage(_ a: APIAlert) -> String {
        guard let code = AlertEvent.Code(rawValue: a.code) else { return a.code }
        return AlertEvent(code: code, level: AlertEvent.Level(rawValue: a.level) ?? .info,
                          deviceSerial: a.deviceSerial, params: a.params).message(locale: uiLocale)
    }

    // MARK: PVS host (sunpulsed config.json)

    static var configURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("SunPulse/config.json")
    }

    func readPVSHost() -> String {
        guard let data = try? Data(contentsOf: Self.configURL),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return "" }
        return obj["host"] as? String ?? ""
    }

    /// Updates only the `host` key; sunpulsed must be restarted to use it.
    func writePVSHost(_ host: String) throws {
        var obj = (try? Data(contentsOf: Self.configURL))
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        obj["host"] = host
        try FileManager.default.createDirectory(at: Self.configURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]).write(to: Self.configURL)
    }
}
