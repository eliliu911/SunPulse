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

    public init(baseURL: URL, username: String = SiteSettings.Defaults.username, password: String,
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
    /// Gateway-side cache names (actual names) that a 200 answer has confirmed exist.
    private var cachesCreated: Set<String> = []
    /// Logical cache id → name used on the gateway. A rebuilt cache gets a new suffixed name, so a
    /// cache the gateway silently dropped is never asked for by its old name again.
    private var cacheNames: [String: String] = [:]
    /// Logical caches that kept failing right after a rebuild: plain match until then.
    private var cacheOffUntil: [String: Date] = [:]
    /// Queries that stay 400 right after a fresh login (e.g. the inverter match at night): treated
    /// as "nothing there" without logging in again until then.
    private var quietUntil: [String: Date] = [:]
    private var lastLogin: Date?
    private var onRelogin: (@Sendable (String) -> Void)?
    /// Re-logins after a rejected request (not counting the first login or the periodic one).
    public private(set) var relogins = 0

    /// One session for everything: log in once, then again only when the gateway rejects it
    /// (400 0x0040 / 401 / 403, see `query`). No periodic re-login: each login costs the PVS6 more
    /// than a query.
    public static let quietPeriod: TimeInterval = 15 * 60
    /// At night the inverter match stays 400 until the panels wake: try it once an hour instead
    /// (set by the collector, which knows the site's sunrise). Meters are separate keys and are
    /// unaffected: they answer 200 day and night.
    public static let nightQuietPeriod: TimeInterval = 3600
    public static let cacheOffPeriod: TimeInterval = 3600
    /// A re-login whose retry still got 400 ("nothing there", not a dropped session). For this long
    /// afterwards, on the same session, another match answering 400 is taken as empty without a
    /// further login (the inverter match and its blob fallback used to log in once each).
    public static let futileReloginWindow: TimeInterval = 60
    private var futileReloginAt: Date?
    /// Quiet period applied to the next query that stays 400 after a re-login.
    private var currentQuietPeriod: TimeInterval = PVSClient.quietPeriod
    /// The collector sets `nightQuietPeriod` (or less, up to sunrise) at night, `quietPeriod` by day.
    public func setQuietPeriod(_ seconds: TimeInterval) { currentQuietPeriod = max(60, seconds) }
    /// `Cookie` header captured from the login response. Sent by hand on every request,
    /// so it does not depend on URLSession cookie storage accepting the gateway's cookie.
    private var cookieHeader: String?

    /// One HTTP request at a time: callers (live / devices / gateway loops) queue here instead of
    /// piling concurrent requests onto the gateway when it is slow.
    private var busy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    /// Requests currently on the wire (0 or 1) and the most ever seen, for tests and diagnostics.
    public private(set) var inFlight = 0
    /// Every HTTP request sent (logins included), for the request-rate figures in /status.
    public private(set) var requestCount = 0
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
        req.setValue(Self.acceptEncoding, forHTTPHeaderField: "Accept-Encoding")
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
        lastLogin = Date()
        cachesCreated.removeAll()
    }

    /// Called with a short reason whenever a rejected request forces a new login.
    public func setReloginHandler(_ handler: (@Sendable (String) -> Void)?) { onRelogin = handler }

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
        let now = Date()
        let useCache = cache.flatMap { (cacheOffUntil[$0] ?? .distantPast) > now ? nil : $0 }
        let result = try await query(key: match, isMatch: true) { [unowned self] in
            await self.matchItems(match: match, cache: useCache)
        } renew: { [unowned self] in
            if let useCache { await self.renewCache(useCache) }
        } stillFailing: { [unowned self] in
            if let useCache { await self.disableCache(useCache) }
        } succeeded: { [unowned self] in
            if let useCache { await self.markCreated(useCache) }
        }
        return result.filter { !Self.redactedVariables.contains($0.key) }
    }

    public func vars(names: [String]) async throws -> [String: Any] {
        let safe = names.filter { !Self.redactedVariables.contains($0) }.joined(separator: ",")
        return try await query(key: safe, isMatch: false) {
            [URLQueryItem(name: "name", value: safe), URLQueryItem(name: "fmt", value: "obj")]
        } renew: {} stillFailing: {} succeeded: {}
    }

    private func matchItems(match: String, cache: String?) -> [URLQueryItem] {
        var items = [URLQueryItem(name: "fmt", value: "obj")]
        guard let cache else { items.insert(URLQueryItem(name: "match", value: match), at: 0); return items }
        let name = cacheNames[cache] ?? cache
        if !cachesCreated.contains(name) { items.insert(URLQueryItem(name: "match", value: match), at: 0) }
        items.append(URLQueryItem(name: "cache", value: name))
        return items
    }

    private func renewCache(_ cache: String) {
        cacheNames[cache] = cache + "_" + String(Int(Date().timeIntervalSince1970), radix: 36)
    }
    private func disableCache(_ cache: String) { cacheOffUntil[cache] = Date().addingTimeInterval(Self.cacheOffPeriod) }
    private func markCreated(_ cache: String) {
        cachesCreated.insert(cacheNames[cache] ?? cache)
        cacheOffUntil[cache] = nil
    }

    /// One `/vars` request with recovery: a 400 / 401 / 403 means the gateway dropped our session or
    /// cache (the PVS6 says 400 "Bad request" 0x0040, not 401). Log in again, rebuild the cache under
    /// a new name and retry once. If it still fails, a match answers "nothing there" (400/404) and a
    /// cached query falls back to a plain match for a while; anything else is an error, and the
    /// collector's exponential backoff (capped at 5 minutes) spaces out the next attempts.
    private func query(key: String, isMatch: Bool, items: () async -> [URLQueryItem],
                       renew: () async -> Void, stillFailing: () async -> Void,
                       succeeded: () async -> Void) async throws -> [String: Any] {
        try await ensureSession()
        var (data, status) = try await send(url("/vars", query: await items()))
        let now = Date()
        var quiet = status == 400 && (quietUntil[key] ?? .distantPast) > now
        // Just logged in again and the retry still said 400: the session is fresh, so another
        // match's 400 means "nothing there" too. Quiet it without another login.
        if status == 400, isMatch, !quiet, let futile = futileReloginAt,
           now.timeIntervalSince(futile) < Self.futileReloginWindow,
           let last = lastLogin, last <= futile {
            quiet = true
            quietUntil[key] = now.addingTimeInterval(currentQuietPeriod)
        }
        if [400, 401, 403].contains(status) && !quiet {
            relogins += 1
            onRelogin?("HTTP \(status) \(Self.errorCode(data) ?? "") on \(isMatch ? "match " : "name ")\(key)")
            try await sharedLogin()
            await renew()
            (data, status) = try await send(url("/vars", query: await items()))
            if status == 400 {
                await stillFailing()
                quietUntil[key] = now.addingTimeInterval(currentQuietPeriod)
                futileReloginAt = Date()
            }
        }
        if status == 200 {
            quietUntil[key] = nil
            let obj = try VarserverParser.decodeObject(data)
            await succeeded()
            return obj
        }
        // varserver answers 400/404 when a match finds no variables (e.g. a path layout this
        // firmware does not use, or the inverters at night). Treat that as "nothing there".
        if [400, 404].contains(status), isMatch { return [:] }
        throw PVSError.http(status: status, body: Self.snippet(data))
    }

    private func ensureSession() async throws {
        if !loggedIn { try await sharedLogin() }
    }

    /// A login in progress; callers that need a session meanwhile wait for it instead of sending
    /// their own (the actor is re-entered at every await, so without this the live, device and
    /// gateway loops starting together would each log in).
    private var loginTask: Task<Void, Error>?

    private func sharedLogin() async throws {
        if let t = loginTask { return try await t.value }
        let t = Task { try await self.login() }
        loginTask = t
        defer { loginTask = nil }
        try await t.value
    }

    /// Sent on every request. URLSession would offer `br` (and `deflate`) over HTTPS; the PVS6's
    /// small web server gets plain gzip only.
    public static let acceptEncoding = "gzip"


    /// `"errorcode" : "0x0040"` from a varserver error body.
    static func errorCode(_ data: Data) -> String? {
        let text = snippet(data)
        guard let r = text.range(of: #"0x[0-9A-Fa-f]{4}"#, options: .regularExpression) else { return nil }
        return String(text[r])
    }

    // MARK: Reachability probe

    /// The lightest possible check while the gateway is down: one `GET /vars?name=/sys/info/sw_rev`
    /// on the current session, no login, no cache, no fallback. Any varserver answer (200, or the
    /// 400 / 401 / 403 of a dropped session) means it is back up; the caller then logs in once.
    /// 5xx (still booting), timeouts and refused connections throw.
    public func probe() async throws {
        let (data, status) = try await send(url("/vars", query: [URLQueryItem(name: "name", value: "/sys/info/sw_rev"),
                                                                 URLQueryItem(name: "fmt", value: "obj")]))
        if status == 200 { return }
        if [400, 401, 403].contains(status) { loggedIn = false; return }
        throw PVSError.http(status: status, body: Self.snippet(data))
    }

    /// One fresh login (recovery after an outage).
    public func relogin() async throws { try await login() }

    // MARK: Diagnostics (read-only GETs on the existing session)

    /// Plain `GET /vars?match=<m>&fmt=obj` without a cache. Returns the HTTP status and, on 200, the
    /// variables (minus `redactedVariables`). A rejected session is renewed once, like `query`.
    public func diagnosticVars(match: String) async throws -> (status: Int, vars: [String: Any]) {
        let items = [URLQueryItem(name: "match", value: match), URLQueryItem(name: "fmt", value: "obj")]
        let (data, status) = try await diagnosticGet(path: "/vars", query: items)
        guard status == 200 else { return (status, [:]) }
        let obj = (try? VarserverParser.decodeObject(data)) ?? [:]
        return (status, obj.filter { !Self.redactedVariables.contains($0.key) })
    }

    /// `GET <path>?<query>` with the session cookie; never a write. 401/403 → log in once and retry.
    public func diagnosticGet(path: String, query: [URLQueryItem]) async throws -> (Data, Int) {
        try await ensureSession()
        var (data, status) = try await send(url(path, query: query))
        if [401, 403].contains(status) {
            try await login()
            (data, status) = try await send(url(path, query: query))
        }
        return (data, status)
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

    static func snippet(_ data: Data) -> String {
        String(decoding: data.prefix(200), as: UTF8.self)
    }

    private func send(_ url: URL) async throws -> (Data, Int) {
        var req = URLRequest(url: url)
        if let cookieHeader { req.setValue(cookieHeader, forHTTPHeaderField: "Cookie") }
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue(Self.acceptEncoding, forHTTPHeaderField: "Accept-Encoding")
        let (data, resp) = try await perform(req)
        if let mismatch = trust.mismatch { throw mismatch }
        return (data, (resp as? HTTPURLResponse)?.statusCode ?? 0)
    }

    /// The only place a request goes out; serialised by `acquire` / `release`.
    private func perform(_ req: URLRequest) async throws -> (Data, URLResponse) {
        await acquire()
        trust.resetMismatch()
        inFlight += 1
        requestCount += 1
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
/// With no pin it accepts any certificate (not trust-on-first-use) and exposes the fingerprint so the
/// app can offer to pin it; setup pins what its connection test saw, and Settings › Device warns
/// while no pin is set.
final class CertificateTrust: NSObject, URLSessionDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private let pinned: String?
    private var _observed: String?
    private var _mismatch: PVSError?

    init(pinnedSHA256: String?) { self.pinned = pinnedSHA256?.lowercased() }

    var observed: String? { lock.withLock { _observed } }
    var mismatch: PVSError? { lock.withLock { _mismatch } }
    /// Called before each request (requests are serialised), so a mismatch only fails the request
    /// whose handshake saw it.
    func resetMismatch() { lock.withLock { _mismatch = nil } }

    /// One handshake: records the fingerprint and decides. Never latched: a matching certificate
    /// clears an earlier mismatch (the gateway can briefly serve another certificate while it
    /// restarts; that must not block it until sunpulsed restarts).
    func accept(fingerprint fp: String) -> Bool {
        lock.withLock {
            _observed = fp
            if let pinned, pinned != fp {
                _mismatch = .certificateMismatch(expected: pinned, actual: fp)
                return false
            }
            _mismatch = nil
            return true
        }
    }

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
        guard accept(fingerprint: fp) else {
            completionHandler(.cancelAuthenticationChallenge, nil)
            return
        }
        completionHandler(.useCredential, URLCredential(trust: serverTrust))
    }
}
