import Foundation

/// Site-level totals from `/sys/livedata/*`.
/// Sign conventions (from pypvs): `netKW` > 0 = importing from the grid, < 0 = exporting.
/// `essKW` > 0 = battery discharging, < 0 = charging.
public struct LiveData: Sendable, Equatable, Codable {
    public var time: Date
    public var pvKW: Double
    public var pvLifetimeKWh: Double?
    /// nil on PV-only sites, where varserver reports net/site_load as "nan".
    public var netKW: Double?
    public var netLifetimeKWh: Double?
    public var loadKW: Double?
    public var loadLifetimeKWh: Double?
    public var essKW: Double?
    public var essLifetimeKWh: Double?
    /// Battery state of charge, 0...1.
    public var soc: Double?
    public var backupMinutesRemaining: Double?
    public var midState: String?

    public var isExporting: Bool { (netKW ?? 0) < 0 }
}

/// One AC microinverter (one panel), from `/sys/devices/inverter/{n}/*`
/// or `/sys/devices/{id}/inverter/data`, depending on firmware.
public struct InverterReading: Sendable, Equatable, Codable, Identifiable {
    public var id: String { serial }
    public var serial: String
    public var model: String
    public var measuredAt: Date?
    public var acKW: Double
    public var acVolts: Double?
    public var acAmps: Double?
    public var frequencyHz: Double?
    public var heatsinkC: Double?
    public var lifetimeKWh: Double?
    public var dcVolts: Double?
    public var dcAmps: Double?
    public var dcKW: Double?
}

/// Built-in PVS6 revenue meters. Serial suffix `p` = production, `c` = consumption
/// (inferred from the SunStrong LocalAPI examples; confirm on the real device).
public struct MeterReading: Sendable, Equatable, Codable, Identifiable {
    public enum Kind: String, Sendable, Codable { case production, consumption, unknown }

    public var id: String { serial }
    public var serial: String
    public var model: String
    public var kind: Kind
    public var measuredAt: Date?
    public var totalKW: Double
    public var l1KW: Double?
    public var l2KW: Double?
    public var reactiveKVar: Double?
    public var apparentKVA: Double?
    public var powerFactor: Double?
    public var l1nVolts: Double?
    public var l2nVolts: Double?
    public var l12Volts: Double?
    public var l1Amps: Double?
    public var l2Amps: Double?
    public var frequencyHz: Double?
    /// `posLtea3phsumKwh`: lifetime energy imported from the grid.
    public var importedKWh: Double?
    /// `negLtea3phsumKwh`: lifetime energy exported to the grid.
    public var exportedKWh: Double?
    /// `netLtea3phsumKwh`.
    public var netKWh: Double?
    public var ctScaleFactor: Double?

    static func kind(forSerial serial: String, model: String) -> Kind {
        let tail = (serial.last ?? model.last).map { Character($0.lowercased()) }
        switch tail {
        case "p": return .production
        case "c": return .consumption
        default: return .unknown
        }
    }
}

/// The PVS6 itself, from `/sys/info/*`.
public struct GatewayInfo: Sendable, Equatable, Codable {
    public var serial: String?
    public var model: String?
    public var softwareVersion: String?
    public var hardwareVersion: String?
    public var uptimeSeconds: Double?
    public var cpuPercent: Double?
    public var ramPercent: Double?
    public var flashPercent: Double?
    /// From `/sys/pvs/flashwear_type_b` (hex, ×10 = percent).
    public var flashWearPercent: Double?
}

/// Everything one poll cycle produced.
public struct PVSSnapshot: Sendable, Equatable, Codable {
    public var live: LiveData?
    public var inverters: [InverterReading]
    public var meters: [MeterReading]
    public var gateway: GatewayInfo?
}
