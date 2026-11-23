import CryptoKit
import Foundation
import Security

public enum PVSError: Error, Equatable, Sendable {
    case authenticationFailed(status: Int)
    /// `body` is the first 200 characters of the response, for diagnosis.
    case http(status: Int, body: String)
    case unexpectedFormat(String)
    case certificateMismatch(expected: String, actual: String)
}

/// Connection settings. The password is read from the Keychain by the caller and never persisted here.
public struct PVSConfiguration: Sendable {
    public var baseURL: URL
    public var username: String
    public var password: String
    /// SHA-256 of the gateway's leaf certificate (hex). `nil` = trust on first use.
    public var pinnedCertificateSHA256: String?
    public var timeout: TimeInterval

    public init(baseURL: URL, username: String = "ssm_owner", password: String,
                pinnedCertificateSHA256: String? = nil, timeout: TimeInterval = 10) {
        self.baseURL = baseURL
        self.username = username
        self.password = password
        self.pinnedCertificateSHA256 = pinnedCertificateSHA256
        self.timeout = timeout
    }
}

/// Read-only client for the PVS6 varserver FCGI API (`/auth`, `/vars`).
/// Logs in lazily, keeps the session token from the login response (JSON body or Set-Cookie), and logs in again once on 401/403
/// (or 400/500 whose body mentions the session). A `match` query that finds nothing
/// (400/404 otherwise) is returned as an empty result.
public actor PVSClient {
    public static let matchLivedata = "/sys/livedata/"
    public static let matchInverters = "/sys/devices/inverter/"
    public static let matchInverterBlobs = "inverter/data"
    public static let matchMeters = "/sys/devices/meter/"
    public static let matchMeterBlobs = "meter/data"
    public static let matchInfo = "/sys/info/"

    /// Variables we never read or log.
    public static let redactedVariables: Set<String> = ["/sys/info/wpa_key", "/sys/info/ssid"]

    private let config: PVSConfiguration
    private let session: URLSession
    private let trust: CertificateTrust
    private var loggedIn = false
    private var cachesCreated: Set<String> = []
    /// `Cookie` header captured from the login response. Sent by hand on every request,
    /// so it does not depend on URLSession cookie storage accepting the gateway's cookie.
    private var cookieHeader: String?

    /// One HTTP request at a time: callers (live / devices / gateway loops) queue here instead of
    /// piling concurrent requests onto the gateway when it is slow.
    private var busy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    /// Requests currently on the wire (0 or 1) and the most ever seen, for tests and diagnostics.
    public private(set) var inFlight = 0
    public private(set) var maxInFlight = 0

    public init(configuration: PVSConfiguration) {
        self.init(configuration: configuration, protocolClasses: nil)
    }

    /// `protocolClasses` lets tests and the stress tool stub the network with a URLProtocol.
    public init(configuration: PVSConfiguration, protocolClasses: [AnyClass]?) {
        self.config = configuration
        self.trust = CertificateTrust(pinnedSHA256: configuration.pinnedCertificateSHA256)
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = configuration.timeout
        // A hung connection must end even if bytes trickle in.
        cfg.timeoutIntervalForResource = configuration.timeout * 2
        cfg.httpMaximumConnectionsPerHost = 1
        // No response cache and no cookie jar: nothing can grow with the number of polls.
        cfg.urlCache = nil
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        cfg.httpShouldSetCookies = false
        cfg.httpCookieStorage = nil
        if let protocolClasses { cfg.protocolClasses = protocolClasses + (cfg.protocolClasses ?? []) }
        self.session = URLSession(configuration: cfg, delegate: trust, delegateQueue: nil)
    }

    /// Fingerprint seen on the last TLS handshake; store it to pin future connections.
    public var observedCertificateSHA256: String? { trust.observed }

    // MARK: Auth

    public func login() async throws {
        var req = URLRequest(url: url("/auth", query: [URLQueryItem(name: "login", value: nil)]))
        let token = Data("\(config.username):\(config.password)".utf8).base64EncodedString()
        req.setValue("Basic \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        let (body, resp) = try await perform(req)
        if let mismatch = trust.mismatch { throw mismatch }
        let http = resp as? HTTPURLResponse
        let status = http?.statusCode ?? 0
        guard status == 200 else { throw PVSError.authenticationFailed(status: status) }
        // PVS6 returns the session token in the JSON body ({"session": "..."}); send it back
        // as `Cookie: session=<token>`. Fall back to Set-Cookie if the body has none.
        cookieHeader = nil
        if let obj = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
           let token = obj["session"] as? String, !token.isEmpty {
            cookieHeader = "session=\(token)"
        } else if let http, let fields = http.allHeaderFields as? [String: String] {
            let cookies = HTTPCookie.cookies(withResponseHeaderFields: fields, for: req.url!)
            if !cookies.isEmpty {
                cookieHeader = cookies.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
            }
        }
        loggedIn = true
        cachesCreated.removeAll()
    }

    public func logout() async {
        guard loggedIn else { return }
        _ = try? await send(url("/auth", query: [URLQueryItem(name: "logout", value: nil)]))
        loggedIn = false
        cookieHeader = nil
    }

    // MARK: Queries

    /// `GET /vars?match=<m>&fmt=obj[&cache=<id>]`. The first call creates the cache,
    /// later calls read it by id only, as SunStrong recommends for frequent polling.
    public func vars(match: String, cache: String? = nil) async throws -> [String: Any] {
        var items = [URLQueryItem(name: "fmt", value: "obj")]
        if let cache {
            if !cachesCreated.contains(cache) { items.insert(URLQueryItem(name: "match", value: match), at: 0) }
            items.append(URLQueryItem(name: "cache", value: cache))
        } else {
            items.insert(URLQueryItem(name: "match", value: match), at: 0)
        }
        let result = try await get("/vars", items)
        if let cache { cachesCreated.insert(cache) }
        return result.filter { !Self.redactedVariables.contains($0.key) }
    }

    public func vars(names: [String]) async throws -> [String: Any] {
        let safe = names.filter { !Self.redactedVariables.contains($0) }
        return try await get("/vars", [URLQueryItem(name: "name", value: safe.joined(separator: ",")),
                                       URLQueryItem(name: "fmt", value: "obj")])
    }

    // MARK: Snapshots

    public func liveData() async throws -> LiveData? {
        var all = try await vars(match: Self.matchLivedata, cache: "sp_live")
        // Some firmware only answers the plain form used by SunPower's own tools.
        if all.isEmpty { all = try await vars(match: "livedata", cache: "ldata") }
        return VarserverParser.liveData(from: all)
    }

    public func inverters() async throws -> [InverterReading] {
        var all = try await vars(match: Self.matchInverters, cache: "sp_inv")
        if all.isEmpty { all = try await vars(match: Self.matchInverterBlobs, cache: "sp_invb") }
        return VarserverParser.inverters(from: all)
    }

    public func meters() async throws -> [MeterReading] {
        var all = try await vars(match: Self.matchMeters, cache: "sp_mtr")
        if all.isEmpty { all = try await vars(match: Self.matchMeterBlobs, cache: "sp_mtrb") }
        return VarserverParser.meters(from: all)
    }

    public func gateway() async throws -> GatewayInfo {
        var all = try await vars(match: Self.matchInfo, cache: "sp_info")
        if let wear = try? await vars(names: ["/sys/pvs/flashwear_type_b"]) { all.merge(wear) { a, _ in a } }
        return VarserverParser.gateway(from: all)
    }

    public func snapshot() async throws -> PVSSnapshot {
        PVSSnapshot(live: try await liveData(), inverters: try await inverters(),
                    meters: try await meters(), gateway: try await gateway())
    }

    // MARK: Plumbing

    private func get(_ path: String, _ query: [URLQueryItem]) async throws -> [String: Any] {
        if !loggedIn { try await login() }
        var (data, status) = try await send(url(path, query: query))
        if Self.needsRelogin(status: status, body: data) {
            // Session expired or cache unknown: log in again once and rebuild caches.
            try await login()
            var retryQuery = query
            if let cache = query.first(where: { $0.name == "cache" })?.value,
               !query.contains(where: { $0.name == "match" }),
               let match = matchForCache(cache) {
                retryQuery.insert(URLQueryItem(name: "match", value: match), at: 0)
            }
            (data, status) = try await send(url(path, query: retryQuery))
        }
        if status == 200 { return try VarserverParser.decodeObject(data) }
        // varserver answers 400/404 when a match finds no variables (e.g. a path layout this
        // firmware does not use). Treat that as "nothing there" so callers can try the other layout.
        if [400, 404].contains(status), query.contains(where: { $0.name == "match" }) { return [:] }
        throw PVSError.http(status: status, body: Self.snippet(data))
    }

    static func needsRelogin(status: Int, body: Data) -> Bool {
        if [401, 403].contains(status) { return true }
        guard [400, 500].contains(status) else { return false }
        let text = snippet(body).lowercased()
        return text.contains("session") || text.contains("auth") || text.contains("login")
    }

    static func snippet(_ data: Data) -> String {
        String(decoding: data.prefix(200), as: UTF8.self)
    }

    private func matchForCache(_ cache: String) -> String? {
        switch cache {
        case "sp_live": return Self.matchLivedata
        case "ldata": return "livedata"
        case "sp_inv": return Self.matchInverters
        case "sp_invb": return Self.matchInverterBlobs
        case "sp_mtr": return Self.matchMeters
        case "sp_mtrb": return Self.matchMeterBlobs
        case "sp_info": return Self.matchInfo
        default: return nil
        }
    }

    private func send(_ url: URL) async throws -> (Data, Int) {
        var req = URLRequest(url: url)
        if let cookieHeader { req.setValue(cookieHeader, forHTTPHeaderField: "Cookie") }
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, resp) = try await perform(req)
        if let mismatch = trust.mismatch { throw mismatch }
        return (data, (resp as? HTTPURLResponse)?.statusCode ?? 0)
    }

    /// The only place a request goes out; serialised by `acquire` / `release`.
    private func perform(_ req: URLRequest) async throws -> (Data, URLResponse) {
        await acquire()
        inFlight += 1
        maxInFlight = max(maxInFlight, inFlight)
        defer { inFlight -= 1; release() }
        return try await session.data(for: req)
    }

    private func acquire() async {
        if !busy { busy = true; return }
        await withCheckedContinuation { waiters.append($0) }
    }

    private func release() {
        if waiters.isEmpty { busy = false } else { waiters.removeFirst().resume() }
    }

    private func url(_ path: String, query: [URLQueryItem]) -> URL {
        var c = URLComponents(url: config.baseURL.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        // varserver expects bare flags like "?login", so build the query by hand.
        c.percentEncodedQuery = query.map { item in
            let name = item.name.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? item.name
            guard let value = item.value else { return name }
            let allowed = CharacterSet.urlQueryAllowed.subtracting(CharacterSet(charactersIn: "&=+"))
            return "\(name)=\(value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value)"
        }.joined(separator: "&")
        return c.url!
    }
}

/// Accepts the gateway's self-signed certificate only when its SHA-256 matches the pin.
/// With no pin it trusts on first use and exposes the fingerprint so the app can store it.
final class CertificateTrust: NSObject, URLSessionDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private let pinned: String?
    private var _observed: String?
    private var _mismatch: PVSError?

    init(pinnedSHA256: String?) { self.pinned = pinnedSHA256?.lowercased() }

    var observed: String? { lock.withLock { _observed } }
    var mismatch: PVSError? { lock.withLock { _mismatch } }

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let serverTrust = challenge.protectionSpace.serverTrust,
              let chain = SecTrustCopyCertificateChain(serverTrust) as? [SecCertificate],
              let leaf = chain.first else {
            completionHandler(.performDefaultHandling, nil)
            return
        }
        let der = SecCertificateCopyData(leaf) as Data
        let fp = SHA256.hash(data: der).map { String(format: "%02x", $0) }.joined()
        lock.withLock { _observed = fp }
        if let pinned, pinned != fp {
            lock.withLock { _mismatch = .certificateMismatch(expected: pinned, actual: fp) }
            completionHandler(.cancelAuthenticationChallenge, nil)
            return
        }
        completionHandler(.useCredential, URLCredential(trust: serverTrust))
    }
}
