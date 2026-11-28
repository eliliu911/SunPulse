import Foundation

public enum APIClientError: Error, Equatable, Sendable {
    /// sunpulsed is not running / not reachable.
    case unreachable
    /// No API token in the Keychain (sunpulsed has never run on this Mac).
    case missingToken
    case unauthorized
    case http(Int)
    case decoding(String)
}

/// Reads the local sunpulsed API. Read-only.
public struct SunPulseAPIClient: Sendable {
    public var baseURL: URL
    public var token: String?
    let session: URLSession

    public init(baseURL: URL, token: String?, session: URLSession? = nil) {
        self.baseURL = baseURL
        self.token = token
        if let session { self.session = session } else {
            let cfg = URLSessionConfiguration.ephemeral
            cfg.timeoutIntervalForRequest = 5
            self.session = URLSession(configuration: cfg)
        }
    }

    public func status() async throws -> APIStatus? { try await get("status") }
    public func live() async throws -> APILive? { try await get("live") }
    public func meters() async throws -> [APIMeter] { try await get("meters") }
    public func inverters() async throws -> [APIInverter] { try await get("inverters") }
    public func gateway() async throws -> APIGateway? { try await get("gateway") }
    /// Hourly health records of the last `days` days (404 before sunpulsed 0.11.4).
    public func gatewayHealth(days: Int = 7) async throws -> [APIGatewayHealth] {
        try await get("gateway/health", [URLQueryItem(name: "days", value: String(days))])
    }
    /// Suggested panel → array assignment (sunpulsed builds with the array model; 404 before).
    public func panelAssignment() async throws -> APIAssignment { try await get("panels/assignment") }
    public func alerts(openOnly: Bool) async throws -> [APIAlert] {
        try await get("alerts", openOnly ? [URLQueryItem(name: "open", value: "true")] : [])
    }
    /// History / filtered list: level, code, overlapping [from, to), or open + changed since.
    public func alerts(level: String? = nil, code: String? = nil, from: Date? = nil, to: Date? = nil,
                       since: Date? = nil, limit: Int = 500) async throws -> [APIAlert] {
        var q = [URLQueryItem(name: "limit", value: String(limit))]
        if let level { q.append(URLQueryItem(name: "level", value: level)) }
        if let code { q.append(URLQueryItem(name: "code", value: code)) }
        if let from { q.append(URLQueryItem(name: "from", value: String(Int(from.timeIntervalSince1970)))) }
        if let to { q.append(URLQueryItem(name: "to", value: String(Int(to.timeIntervalSince1970)))) }
        if let since { q.append(URLQueryItem(name: "since", value: String(Int(since.timeIntervalSince1970)))) }
        return try await get("alerts", q)
    }
    public func acknowledgeAlert(_ id: Int64) async throws -> APIAlert? { try await get("alerts/\(id)/ack", method: "POST") }
    /// kind: hour | today | recovery
    public func muteAlert(_ id: Int64, kind: String) async throws -> APIAlert? {
        try await get("alerts/\(id)/mute", method: "POST", body: try JSONEncoder().encode(["kind": kind]))
    }
    public func unmuteAlert(_ id: Int64) async throws -> APIAlert? { try await get("alerts/\(id)/unmute", method: "POST") }
    public func alertRules() async throws -> [APIAlertRule] { try await get("alerts/rules") }

    public func power(from: Date, to: Date, step: Int) async throws -> [APIPowerPoint] {
        try await get("history/power", [URLQueryItem(name: "from", value: String(Int(from.timeIntervalSince1970))),
                                        URLQueryItem(name: "to", value: String(Int(to.timeIntervalSince1970))),
                                        URLQueryItem(name: "step", value: String(step))])
    }
    /// `period`: day | month | year; `from`/`to`: YYYY-MM-DD (to exclusive).
    public func energy(period: String, from: String? = nil, to: String? = nil) async throws -> [APIEnergy] {
        var q = [URLQueryItem(name: "period", value: period)]
        if let from { q.append(URLQueryItem(name: "from", value: from)) }
        if let to { q.append(URLQueryItem(name: "to", value: to)) }
        return try await get("history/energy", q)
    }

    /// One period of the History page (sunpulsed ≥ 0.6.0). `period`: day | week | month | year.
    public func history(period: String, start: String) async throws -> APIHistory {
        try await get("history", [URLQueryItem(name: "period", value: period), URLQueryItem(name: "start", value: start)])
    }

    /// 15-minute energy slots (needs a sunpulsed with `/history/energy/slots`).
    public func energySlots(from: Date, to: Date) async throws -> [APIEnergySlot] {
        try await get("history/energy/slots", [URLQueryItem(name: "from", value: String(Int(from.timeIntervalSince1970))),
                                               URLQueryItem(name: "to", value: String(Int(to.timeIntervalSince1970)))])
    }

    /// Energy across data gaps (total only; sunpulsed ≥ build 2026-11-23).
    public func energyGaps(from: Date, to: Date) async throws -> [APIEnergyGap] {
        try await get("history/energy/gaps", [URLQueryItem(name: "from", value: String(Int(from.timeIntervalSince1970))),
                                              URLQueryItem(name: "to", value: String(Int(to.timeIntervalSince1970)))])
    }

    public func inverterHistory(serial: String, from: Date, to: Date, step: Int = 300) async throws -> [APIInverterPoint] {
        try await get("history/inverter", [URLQueryItem(name: "serial", value: serial)] + range(from, to, step))
    }

    public func inverterMedian(from: Date, to: Date, step: Int = 300) async throws -> [APIInverterPoint] {
        try await get("history/inverters/median", range(from, to, step))
    }

    /// Per-panel 15-minute slots in [from, to) for some panels (sunpulsed ≥ 0.11.22).
    public func panelSlots(from: Date, to: Date, serials: [String]) async throws -> [APIInverterSlot] {
        try await get("history/inverters/slots", [URLQueryItem(name: "from", value: String(Int(from.timeIntervalSince1970))),
                                                  URLQueryItem(name: "to", value: String(Int(to.timeIntervalSince1970))),
                                                  URLQueryItem(name: "serial", value: serials.joined(separator: ","))])
    }

    /// Power curve and daily energy for one panel (`/inverters/{serial}/history`).
    public func panelHistory(serial: String, from: Date, to: Date, step: Int = 300) async throws -> APIPanelHistory {
        let safe = serial.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? serial
        return try await get("inverters/\(safe)/history", range(from, to, step))
    }

    /// Read-only gateway diagnostic (`/diagnostics/inventory`): sunpulsed sends a few GETs on its
    /// session and saves inventory.json. Slow (several gateway round trips), hence its own timeout.
    public func inventory() async throws -> APIInventory {
        guard let token, !token.isEmpty else { throw APIClientError.missingToken }
        var req = URLRequest(url: baseURL.appendingPathComponent("api/v1/diagnostics/inventory"), timeoutInterval: 300)
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let data: Data, resp: URLResponse
        do { (data, resp) = try await URLSession.shared.data(for: req) } catch { throw APIClientError.unreachable }
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if status == 401 { throw APIClientError.unauthorized }
        guard status == 200 else { throw APIClientError.http(status) }
        do { return try JSONDecoder().decode(APIInventory.self, from: data) }
        catch { throw APIClientError.decoding("\(error)") }
    }

    func range(_ from: Date, _ to: Date, _ step: Int) -> [URLQueryItem] {
        [URLQueryItem(name: "from", value: String(Int(from.timeIntervalSince1970))),
         URLQueryItem(name: "to", value: String(Int(to.timeIntervalSince1970))),
         URLQueryItem(name: "step", value: String(step))]
    }

    /// Asks sunpulsed to poll the gateway now (sunpulsed ≥ 0.8.0; older ones answer 404).
    public func pollNow() async throws { let _: Bool = try await get("poll", method: "POST") }

    func get<T: Decodable>(_ path: String, _ query: [URLQueryItem] = [], method: String = "GET", body: Data? = nil) async throws -> T {
        guard let token, !token.isEmpty else { throw APIClientError.missingToken }
        var c = URLComponents(url: baseURL.appendingPathComponent("api/v1/\(path)"), resolvingAgainstBaseURL: false)!
        if !query.isEmpty { c.queryItems = query }
        var req = URLRequest(url: c.url!)
        req.httpMethod = method
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body { req.httpBody = body; req.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        let data: Data, resp: URLResponse
        do { (data, resp) = try await session.data(for: req) } catch { throw APIClientError.unreachable }
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if status == 401 { throw APIClientError.unauthorized }
        guard status == 200 else { throw APIClientError.http(status) }
        return try Self.decode(data)
    }

    public static func decode<T: Decodable>(_ data: Data) throws -> T {
        do { return try JSONDecoder().decode(APIEnvelope<T>.self, from: data).data }
        catch { throw APIClientError.decoding("\(error)") }
    }
}

public struct APIInventory: Decodable, Sendable, Equatable {
    public var generatedAt: String
    public var verdict: String
}
