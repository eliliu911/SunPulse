import Foundation
import SunPulseKit

// Read-only PVS6 probe.
//
//   swift run sunpulse-probe https://<pvs-address> > probe.json
//
// Password: env SUNPULSE_PVS_PASSWORD, else the Keychain item saved by the app
// (service "app.sunpulse", account "pvs"), else an interactive prompt.
// Only GET /auth?login, /vars?match=..., /auth?logout are sent. No variable is written.
// Serial numbers are masked to their last 4 characters in the output.

func j(_ v: Any?) -> Any {
    if let d = v as? Double, !d.isFinite { return NSNull() }
    return v ?? NSNull()
}

/// JSONSerialization aborts on NaN/inf, which varserver sends as "nan" strings that may have
/// been parsed; replace any non-finite number with the string "NaN" so the report is always written.
func jsonSafe(_ v: Any) -> Any {
    switch v {
    case let d as [String: Any]: return d.mapValues(jsonSafe)
    case let a as [Any]: return a.map(jsonSafe)
    case let n as NSNumber where !(n is Bool) && !n.doubleValue.isFinite: return "NaN"
    case let d as Double where !d.isFinite: return "NaN"
    default: return v
    }
}

func mask(_ s: String) -> String { s.count <= 4 ? s : String(repeating: "•", count: s.count - 4) + s.suffix(4) }

func readPassword() -> String {
    if let env = ProcessInfo.processInfo.environment["SUNPULSE_PVS_PASSWORD"], !env.isEmpty { return env }
    if let saved = try? KeychainStore().get(account: "pvs") { return saved }
    guard let p = getpass("PVS password: ") else { return "" }
    return String(cString: p)
}

func sanitize(_ vars: [String: Any]) -> [String: Any] {
    var out: [String: Any] = [:]
    for (k, v) in vars {
        if k.hasSuffix("/sn") || k.hasSuffix("serialnum"), let s = v as? String { out[k] = mask(s); continue }
        if var blob = v as? [String: Any] {
            if let sn = blob["sn"] as? String { blob["sn"] = mask(sn) }
            out[k] = blob; continue
        }
        out[k] = v
    }
    return out
}

let args = CommandLine.arguments
guard args.count >= 2, let base = URL(string: args[1]) else {
    FileHandle.standardError.write(Data("usage: sunpulse-probe https://<pvs-address>\n".utf8))
    exit(2)
}

let client = PVSClient(configuration: PVSConfiguration(baseURL: base, password: readPassword(), timeout: 30))

/// Runs one step; records its error instead of aborting, so probe.json is always written.
func attempt<T>(_ report: inout [String: Any], _ key: String, _ body: () async throws -> T) async -> T? {
    do { return try await body() } catch {
        var errors = report["errors"] as? [String: String] ?? [:]
        errors[key] = "\(error)"
        report["errors"] = errors
        return nil
    }
}

var report: [String: Any] = [:]
if await attempt(&report, "login", { try await client.login() }) != nil {
    var queries: [String: Any] = [:]
    for (label, match) in [("livedata", PVSClient.matchLivedata),
                           ("inverters_per_field", PVSClient.matchInverters),
                           ("inverters_blob", PVSClient.matchInverterBlobs),
                           ("meters_per_field", PVSClient.matchMeters),
                           ("meters_blob", PVSClient.matchMeterBlobs),
                           ("info", PVSClient.matchInfo),
                           // Plain forms, as in a working `curl .../vars?match=livedata`.
                           ("plain_livedata", "livedata"),
                           ("plain_inverter", "inverter"),
                           ("plain_meter", "meter"),
                           ("plain_info", "info"),
                           ("plain_ess", "ess"),
                           ("plain_transfer_switch", "transfer_switch")] {
        do {
            let vars = try await client.vars(match: match)
            queries[label] = ["match": match, "status": vars.isEmpty ? "empty" : "ok",
                              "count": vars.count, "vars": sanitize(vars)] as [String: Any]
        } catch {
            queries[label] = ["match": match, "error": "\(error)", "count": 0] as [String: Any]
        }
    }
    report["queries"] = queries

    var summary: [String: Any] = [:]
    if let live = await attempt(&report, "snapshot.live", { try await client.liveData() }) {
        summary["live_pv_kw"] = j(live?.pvKW)
        summary["live_net_kw"] = j(live?.netKW)
    }
    if let inv = await attempt(&report, "snapshot.inverters", { try await client.inverters() }) {
        summary["inverters"] = inv.count
    }
    if let mtr = await attempt(&report, "snapshot.meters", { try await client.meters() }) {
        summary["meters"] = mtr.map { "\($0.kind.rawValue) \(mask($0.serial))" }
    }
    if let gw = await attempt(&report, "snapshot.gateway", { try await client.gateway() }) {
        summary["firmware"] = j(gw.softwareVersion)
    }
    report["parsed_summary"] = summary
    await client.logout()
}
report["certificate_sha256"] = j(await client.observedCertificateSHA256)

do {
    let data = try JSONSerialization.data(withJSONObject: jsonSafe(report), options: [.prettyPrinted, .sortedKeys])
    FileHandle.standardOutput.write(data)
    FileHandle.standardOutput.write(Data("\n".utf8))
} catch {
    FileHandle.standardError.write(Data("probe failed to encode report: \(error)\n".utf8))
    exit(1)
}
if let errors = report["errors"] as? [String: String], !errors.isEmpty {
    FileHandle.standardError.write(Data("probe finished with errors (see \"errors\" in output): \(errors.keys.sorted())\n".utf8))
}
