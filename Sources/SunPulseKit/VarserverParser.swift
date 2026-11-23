import Foundation

/// Turns `/vars?...&fmt=obj` responses into typed models.
///
/// The varserver returns every scalar as a string ("0.674694"). Device data comes in
/// one of two shapes depending on firmware, and both are handled:
///   1. one variable per field:  `/sys/devices/inverter/0/p3phsumKw` = "0.21"
///   2. one JSON blob per device: `/sys/devices/21/inverter/data` = { "p3phsumKw": 0.21, ... }
///      (the blob may arrive as an object or as a JSON-encoded string)
public enum VarserverParser {

    public enum DeviceKind: String, Sendable { case inverter, meter, ess, transferSwitch = "transfer_switch" }

    // MARK: Top level

    /// Decodes a `fmt=obj` body into `[path: value]`.
    /// Also accepts the default `{"values":[{"name","value"}]}` array format.
    public static func decodeObject(_ data: Data) throws -> [String: Any] {
        let json = try JSONSerialization.jsonObject(with: data)
        guard let obj = json as? [String: Any] else { throw PVSError.unexpectedFormat("top level is not an object") }
        if let values = obj["values"] as? [[String: Any]] {
            var out: [String: Any] = [:]
            for item in values {
                if let name = item["name"] as? String { out[name] = item["value"] ?? NSNull() }
            }
            return out
        }
        return obj
    }

    // MARK: Livedata

    public static func liveData(from vars: [String: Any]) -> LiveData? {
        func v(_ key: String) -> Double? { double(vars["/sys/livedata/\(key)"]) }
        // Only pv_p is required: PV-only sites report net_p / site_load_p as "nan".
        guard let pv = v("pv_p") else { return nil }
        let net = v("net_p")
        let time = v("time").map { Date(timeIntervalSince1970: $0) } ?? Date()
        return LiveData(
            time: time,
            pvKW: pv,
            pvLifetimeKWh: v("pv_en"),
            netKW: net,
            netLifetimeKWh: v("net_en"),
            loadKW: v("site_load_p") ?? net.map { max(0, pv + $0) },
            loadLifetimeKWh: v("site_load_en"),
            essKW: v("ess_p"),
            essLifetimeKWh: v("ess_en"),
            soc: v("soc"),
            backupMinutesRemaining: v("backupTimeRemaining"),
            midState: string(vars["/sys/livedata/midstate"])
        )
    }

    // MARK: Devices

    /// Groups device variables into one field dictionary per device, ordered by index.
    public static func devices(_ kind: DeviceKind, from vars: [String: Any]) -> [[String: Any]] {
        var grouped: [Int: [String: Any]] = [:]
        for (path, value) in vars {
            let parts = path.split(separator: "/").map(String.init) // ["sys","devices",...]
            guard parts.count >= 4, parts[0] == "sys", parts[1] == "devices" else { continue }

            // Shape 1: /sys/devices/<kind>/<n>/<field>
            if parts[2] == kind.rawValue, parts.count == 5, let idx = Int(parts[3]) {
                grouped[idx, default: [:]][parts[4]] = value
                continue
            }
            // Shape 2: /sys/devices/<n>/<kind>/data
            if parts.count == 5, let idx = Int(parts[2]), parts[3] == kind.rawValue, parts[4] == "data" {
                if let blob = value as? [String: Any] {
                    grouped[idx, default: [:]].merge(blob) { _, new in new }
                } else if let text = value as? String,
                          let d = text.data(using: .utf8),
                          let blob = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] {
                    grouped[idx, default: [:]].merge(blob) { _, new in new }
                }
            }
        }
        return grouped.keys.sorted().compactMap { grouped[$0] }
    }

    public static func inverters(from vars: [String: Any]) -> [InverterReading] {
        devices(.inverter, from: vars).compactMap { f in
            guard let sn = string(f["sn"]), !sn.isEmpty else { return nil }
            return InverterReading(
                serial: sn,
                model: string(f["prodMdlNm"]) ?? "",
                measuredAt: date(f["msmtEps"]),
                acKW: double(f["p3phsumKw"]) ?? 0,
                acVolts: double(f["vln3phavgV"]),
                acAmps: double(f["i3phsumA"]),
                frequencyHz: double(f["freqHz"]),
                heatsinkC: double(f["tHtsnkDegc"]),
                lifetimeKWh: double(f["ltea3phsumKwh"]),
                dcVolts: double(f["vMppt1V"]),
                dcAmps: double(f["iMppt1A"]),
                dcKW: double(f["pMppt1Kw"])
            )
        }
    }

    public static func meters(from vars: [String: Any]) -> [MeterReading] {
        devices(.meter, from: vars).compactMap { f in
            guard let sn = string(f["sn"]), !sn.isEmpty else { return nil }
            let model = string(f["prodMdlNm"]) ?? ""
            return MeterReading(
                serial: sn,
                model: model,
                kind: MeterReading.kind(forSerial: sn, model: model),
                measuredAt: date(f["msmtEps"]),
                totalKW: double(f["p3phsumKw"]) ?? 0,
                l1KW: double(f["p1Kw"]),
                l2KW: double(f["p2Kw"]),
                reactiveKVar: double(f["q3phsumKvar"]),
                apparentKVA: double(f["s3phsumKva"]),
                powerFactor: double(f["totPfRto"]),
                l1nVolts: double(f["v1nV"]),
                l2nVolts: double(f["v2nV"]),
                l12Volts: double(f["v12V"]),
                l1Amps: double(f["i1A"]),
                l2Amps: double(f["i2A"]),
                frequencyHz: double(f["freqHz"]),
                importedKWh: double(f["posLtea3phsumKwh"]),
                exportedKWh: double(f["negLtea3phsumKwh"]),
                netKWh: double(f["netLtea3phsumKwh"]),
                ctScaleFactor: double(f["ctSclFctr"])
            )
        }
    }

    public static func gateway(from vars: [String: Any]) -> GatewayInfo {
        func s(_ k: String) -> String? { string(vars[k])?.trimmingCharacters(in: .whitespaces) }
        var wear: Double?
        if let raw = s("/sys/pvs/flashwear_type_b") {
            let hex = raw.hasPrefix("0x") ? String(raw.dropFirst(2)) : raw
            if let n = Int(hex, radix: 16) { wear = min(Double(n) * 10, 100) }
        }
        return GatewayInfo(
            serial: s("/sys/info/serialnum"),
            model: s("/sys/info/model"),
            softwareVersion: s("/sys/info/sw_rev"),
            hardwareVersion: s("/sys/info/hwrev"),
            uptimeSeconds: double(vars["/sys/info/uptime"]),
            cpuPercent: double(vars["/sys/info/cpu_usage"]),
            ramPercent: double(vars["/sys/info/ram_usage"]),
            flashPercent: double(vars["/sys/info/flash_usage"]),
            flashWearPercent: wear
        )
    }

    // MARK: Coercion

    /// Numbers arrive as JSON numbers or strings. varserver reports missing readings as
    /// "nan" (e.g. ess/soc without a battery); those and infinities become nil.
    static func double(_ any: Any?) -> Double? {
        let d: Double?
        switch any {
        case let n as NSNumber: d = n.doubleValue
        case let s as String: d = Double(s.trimmingCharacters(in: .whitespaces))
        default: d = nil
        }
        guard let d, d.isFinite else { return nil }
        return d
    }

    static func string(_ any: Any?) -> String? {
        switch any {
        case let s as String: return s
        case let n as NSNumber: return n.stringValue
        default: return nil
        }
    }

    /// `msmtEps` is ISO 8601 UTC, e.g. "2025-06-28T04:10:00Z".
    static func date(_ any: Any?) -> Date? {
        guard let s = string(any) else { return nil }
        return try? Date(s, strategy: .iso8601)
    }
}
