import Foundation
import SunPulseKit

/// "诊断：读取设备清单" — which device lists the gateway answers, using sunpulsed's own session.
/// Only GETs are sent. The report is written to `inventory.json` next to config.json (0600):
/// variable names and counts per prefix, inverter count and fields, serials masked to the last 4,
/// and secret-looking fields (wpa_key, ssid, password, key, secret, token) left out entirely.
public actor InventoryProbe {
    public static var defaultURL: URL { DaemonConfig.directory.appendingPathComponent("inventory.json") }
    /// At most one run per minute; a second request meanwhile gets the previous report.
    static let minInterval: TimeInterval = 60

    let client: PVSClient
    let config: DaemonConfig
    let output: URL
    var lastRun: Date?
    var last: Data?
    var running = false

    public init(client: PVSClient, config: DaemonConfig, output: URL = InventoryProbe.defaultURL) {
        self.client = client; self.config = config; self.output = output
    }

    static let prefixes = ["/sys/devices/inverter/", "inverter/data", "/sys/devices/meter/", "meter/data",
                           "/sys/devices/", "/sys/info/", "/sys/livedata/", "/sys/pvs/"]
    static let endpoints: [(String, String, [URLQueryItem])] = [
        ("dl_cgi DeviceList", "/cgi-bin/dl_cgi", [URLQueryItem(name: "Command", value: "DeviceList")]),
        ("devices/list", "/devices/list", []),
    ]

    public func run(now: Date = Date()) async throws -> Data {
        if let lastRun, let last, running || now.timeIntervalSince(lastRun) < Self.minInterval { return last }
        running = true
        defer { running = false; lastRun = Date() }

        var report: [String: Any] = ["generatedAt": ISO8601DateFormatter().string(from: now),
                                     "sunpulsed": SunPulseVersion.version]
        var vars: [String: Any] = [:]
        for prefix in Self.prefixes {
            do {
                let (status, found) = try await client.diagnosticVars(match: prefix)
                vars[prefix] = Self.summarize(vars: found, status: status)
            } catch { vars[prefix] = ["error": Self.describe(error)] }
        }
        report["vars"] = vars

        var endpoints: [String: Any] = [:]
        for (label, path, query) in Self.endpoints {
            do {
                let (data, status) = try await client.diagnosticGet(path: path, query: query)
                endpoints[label] = Self.summarize(body: data, status: status)
            } catch { endpoints[label] = ["error": Self.describe(error)] }
        }
        endpoints["legacy host"] = await legacy()
        report["endpoints"] = endpoints
        report["verdict"] = Self.verdict(vars: vars, endpoints: endpoints)

        let data = try JSONSerialization.data(withJSONObject: Self.jsonSafe(report), options: [.prettyPrinted, .sortedKeys])
        try write(data)
        last = data
        return data
    }

    /// Old address, plain dl_cgi DeviceList, 5 s timeout, no credentials sent.
    private func legacy() async -> [String: Any] {
        guard let host = config.legacyHost, !host.isEmpty else { return ["skipped": "legacyHost not configured"] }
        let base = host.contains("://") ? host : "http://\(host)"
        guard let url = URL(string: base + "/cgi-bin/dl_cgi?Command=DeviceList") else { return ["error": "invalid legacyHost"] }
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 5; cfg.timeoutIntervalForResource = 5
        cfg.httpCookieStorage = nil
        let session = URLSession(configuration: cfg, delegate: AcceptAnyLocalCert(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        do {
            let (data, resp) = try await session.data(from: url)
            return Self.summarize(body: data, status: (resp as? HTTPURLResponse)?.statusCode ?? 0)
        } catch { return ["error": Self.describe(error)] }
    }

    private func write(_ data: Data) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true,
                               attributes: [.posixPermissions: 0o700])
        let tmp = output.deletingLastPathComponent().appendingPathComponent(".inventory.\(UUID().uuidString).tmp")
        guard fm.createFile(atPath: tmp.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        guard rename(tmp.path, output.path) == 0 else { try? fm.removeItem(at: tmp); throw CocoaError(.fileWriteUnknown) }
    }

    // MARK: Summaries (pure, tested)

    static let secretWords = ["wpa_key", "ssid", "password", "passwd", "key", "secret", "token", "cookie", "session"]
    static let serialWords = ["sn", "serial", "serialnum", "serial_number"]

    static func isSecret(_ name: String) -> Bool {
        let last = (name.split(separator: "/").last.map(String.init) ?? name).lowercased()
        return secretWords.contains { last.contains($0) }
    }

    static func isSerial(_ name: String) -> Bool {
        let last = (name.split(separator: "/").last.map(String.init) ?? name).lowercased()
        return serialWords.contains(last) || last.hasSuffix("serialnum") || last.hasSuffix("_sn")
    }

    static func mask(_ s: String) -> String { s.count <= 4 ? s : String(repeating: "•", count: s.count - 4) + s.suffix(4) }

    /// Masks serials and drops secrets anywhere in a decoded JSON value.
    static func scrub(_ v: Any, key: String = "") -> Any? {
        if !key.isEmpty && isSecret(key) { return nil }
        switch v {
        case let d as [String: Any]:
            var out: [String: Any] = [:]
            for (k, x) in d { if let y = scrub(x, key: k) { out[k] = y } }
            return out
        case let a as [Any]: return a.compactMap { scrub($0) }
        case let s as String where isSerial(key): return mask(s)
        default: return v
        }
    }

    /// Variable names grouped by the path with numeric indices collapsed (`/sys/devices/inverter/*/p3phsumKw`).
    static func summarize(vars: [String: Any], status: Int) -> [String: Any] {
        let kept = vars.keys.filter { !isSecret($0) }
        var shapes: [String: Int] = [:]
        var devices = Set<String>()
        for name in kept {
            let parts = name.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
            var shape: [String] = []
            for (i, p) in parts.enumerated() {
                if Int(p) != nil, i > 0 { shape.append("*"); devices.insert(parts[..<i].joined(separator: "/") + "/" + p) }
                else { shape.append(p) }
            }
            shapes[shape.joined(separator: "/"), default: 0] += 1
        }
        var out: [String: Any] = ["status": status, "count": kept.count, "names": shapes]
        if !devices.isEmpty { out["indexedDevices"] = devices.count }
        // Inverter blobs (`…/inverter/data` values are objects): count and field names.
        let blobs = kept.compactMap { vars[$0] as? [String: Any] }
        if !blobs.isEmpty {
            out["objects"] = blobs.count
            out["objectFields"] = Array(Set(blobs.flatMap(\.keys)).filter { !isSecret($0) }).sorted()
            out["objectSerials"] = blobs.compactMap { ($0["sn"] ?? $0["serial"]) as? String }.map(mask).sorted()
        }
        let serials = kept.filter(isSerial).compactMap { vars[$0] as? String }.map(mask)
        if !serials.isEmpty { out["serials"] = serials.sorted() }
        return out
    }

    /// dl_cgi style `{"devices": [{"DEVICE_TYPE": "Inverter", "SERIAL": …}, …]}` or anything else.
    static func summarize(body: Data, status: Int) -> [String: Any] {
        var out: [String: Any] = ["status": status, "bytes": body.count]
        guard let json = try? JSONSerialization.jsonObject(with: body) else {
            if status != 200 {
                out["body"] = String(decoding: body.prefix(120), as: UTF8.self)
                    .replacingOccurrences(of: #"\d{6,}"#, with: "…", options: .regularExpression)
            }
            return out
        }
        let list = ((json as? [String: Any])?["devices"] as? [[String: Any]]) ?? (json as? [[String: Any]])
        guard let list else {
            out["topLevelKeys"] = ((json as? [String: Any])?.keys).map { Array($0).filter { !isSecret($0) }.sorted() } ?? []
            return out
        }
        var types: [String: Int] = [:]
        var fields = Set<String>()
        var inverters: [[String: Any]] = []
        for d in list {
            let type = (d["DEVICE_TYPE"] ?? d["TYPE"] ?? d["type"]) as? String ?? "?"
            types[type, default: 0] += 1
            if type.lowercased().contains("inverter") {
                fields.formUnion(d.keys.filter { !isSecret($0) })
                var row: [String: Any] = [:]
                for k in ["SERIAL", "STATE", "STATEDESCR", "MODEL", "DATATIME", "p_3phsum_kw", "ltea_3phsum_kwh"] {
                    if let v = d[k] { row[k] = (k == "SERIAL" ? (v as? String).map(mask) : v) as Any }
                }
                inverters.append(row)
            }
        }
        out["deviceTypes"] = types
        out["inverterCount"] = inverters.count
        out["inverterFields"] = fields.sorted()
        out["inverters"] = inverters
        return out
    }

    static func verdict(vars: [String: Any], endpoints: [String: Any]) -> String {
        let inv = (vars["/sys/devices/inverter/"] as? [String: Any])?["indexedDevices"] as? Int ?? 0
        let blobs = (vars["inverter/data"] as? [String: Any])?["objects"] as? Int ?? 0
        let lists = endpoints.compactMap { label, v -> String? in
            guard let d = v as? [String: Any], let n = d["inverterCount"] as? Int, n > 0 else { return nil }
            return "\(label) (\(n))"
        }
        if inv > 0 || blobs > 0 { return "varserver lists \(max(inv, blobs)) inverters now" + (lists.isEmpty ? "" : "; also " + lists.joined(separator: ", ")) }
        if !lists.isEmpty { return "varserver has no inverters now; inverter list available from " + lists.joined(separator: ", ") }
        return "no inverter list available from the gateway right now"
    }

    static func describe(_ error: Error) -> String {
        if let e = error as? URLError { return "URLError \(e.code.rawValue)" }
        return String(describing: error).replacingOccurrences(of: #"\d{6,}"#, with: "…", options: .regularExpression)
    }

    static func jsonSafe(_ v: Any) -> Any {
        switch v {
        case let d as [String: Any]: return d.mapValues(jsonSafe)
        case let a as [Any]: return a.map(jsonSafe)
        case let n as NSNumber where !(n is Bool) && !n.doubleValue.isFinite: return "NaN"
        case let d as Double where !d.isFinite: return "NaN"
        default: return v
        }
    }
}

/// The legacy address is a LAN device with a self-signed certificate (if https at all).
private final class AcceptAnyLocalCert: NSObject, URLSessionDelegate, Sendable {
    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        if let trust = challenge.protectionSpace.serverTrust { completionHandler(.useCredential, URLCredential(trust: trust)) }
        else { completionHandler(.performDefaultHandling, nil) }
    }
}
