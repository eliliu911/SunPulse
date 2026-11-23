import Foundation

// Mirrors of the sunpulsed JSON (`{"data": …}`). Times are UTC epoch seconds.

public struct APIEnvelope<T: Decodable>: Decodable { public var data: T }

public struct APIStatus: Codable, Sendable, Equatable {
    public struct Task: Codable, Sendable, Equatable {
        public var lastSuccess: Int64?
        public var lastAttempt: Int64?
        public var lastError: String?
        public var consecutiveFailures: Int
    }
    public var startedAt: Int64
    public var live: Task
    public var devices: Task
    public var gateway: Task
    public var online: Bool
    /// nil for sunpulsed builds older than 0.3.0.
    public var version: String?
    /// true only from the development demo server (mock gateway).
    public var demo: Bool?
}

public struct APILive: Codable, Sendable, Equatable {
    public var ts: Int64
    public var pvKW: Double
    public var gridKW: Double?
    public var loadKW: Double?
    public var pvSource: String
    public var gridSource: String?
    public var essKW: Double?
    public var soc: Double?
    public var pvLifetimeKWh: Double?
    public var importedLifetimeKWh: Double?
    public var exportedLifetimeKWh: Double?
    /// Gateway clock at this sample (sunpulsed ≥ 0.3.0).
    public var deviceTs: Int64?
    /// Live poll round trip in ms (sunpulsed ≥ 0.3.0).
    public var latencyMs: Int?

    public init(ts: Int64, pvKW: Double, gridKW: Double?, loadKW: Double?, pvSource: String = "livedata",
                gridSource: String? = nil) {
        self.ts = ts; self.pvKW = pvKW; self.gridKW = gridKW; self.loadKW = loadKW
        self.pvSource = pvSource; self.gridSource = gridSource
    }

    public var date: Date { Date(timeIntervalSince1970: TimeInterval(ts)) }
    /// Power flowing to the grid now (kW, ≥ 0).
    public var exportKW: Double { max(0, -(gridKW ?? 0)) }
    /// Power drawn from the grid now (kW, ≥ 0).
    public var importKW: Double { max(0, gridKW ?? 0) }
    /// Gateway clock minus Mac clock, seconds (negative = gateway behind).
    public var clockOffset: Int64? { deviceTs.map { $0 - ts } }
    /// Solar used by the home now.
    public var solarToHomeKW: Double { flows.solarToHome }

    /// The three energy-flow branches, always consistent with each other (conservation):
    /// solar→home = min(pv, load), solar→grid = max(pv − load, 0), grid→home = max(load − pv, 0).
    /// Load is the home meter when present, otherwise pv + net grid.
    public var flows: (solarToHome: Double, solarToGrid: Double, gridToHome: Double) {
        let pv = max(0, pvKW.isFinite ? pvKW : 0)
        let load = max(0, loadKW ?? (pv + (gridKW ?? 0)))
        return (min(pv, load), max(pv - load, 0), max(load - pv, 0))
    }
}

public struct APIMeter: Codable, Sendable, Equatable, Identifiable {
    public var id: String { serial }
    public var ts: Int64
    public var serial: String
    public var kind: String
    public var measuredAt: Int64?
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
    public var importedKWh: Double?
    public var exportedKWh: Double?
    public var netKWh: Double?
}

public struct APIInverter: Codable, Sendable, Equatable, Identifiable {
    public var id: String { serial }
    public var ts: Int64
    public var serial: String
    public var model: String?
    public var measuredAt: Int64?
    public var acKW: Double
    public var acVolts: Double?
    public var acAmps: Double?
    public var frequencyHz: Double?
    public var heatsinkC: Double?
    public var dcVolts: Double?
    public var dcAmps: Double?
    public var dcKW: Double?
    public var lifetimeKWh: Double?
    public var todayKWh: Double?
    /// Inventory fields (sunpulsed ≥ 0.3.0 with the panel inventory).
    public var firstSeen: Int64?
    public var lastSeen: Int64?
    public var roof: String?
    /// producing | sleeping | low | offline
    public var status: String?
}

public struct APIPanelDay: Codable, Sendable, Equatable, Identifiable {
    public var id: String { day }
    public var day: String
    public var kWh: Double
}

public struct APIPanelHistory: Codable, Sendable, Equatable {
    public var power: [APIInverterPoint]
    public var daily: [APIPanelDay]
    public init(power: [APIInverterPoint], daily: [APIPanelDay]) { self.power = power; self.daily = daily }
}

public struct APIInverterPoint: Codable, Sendable, Equatable, Identifiable {
    public var id: Int64 { ts }
    public var ts: Int64
    public var kW: Double
    public var date: Date { Date(timeIntervalSince1970: TimeInterval(ts)) }
}

public struct APIGateway: Codable, Sendable, Equatable {
    public var ts: Int64
    public var model: String?
    public var softwareVersion: String?
    public var hardwareVersion: String?
    public var uptimeSeconds: Double?
    public var cpuPercent: Double?
    public var ramPercent: Double?
    public var flashPercent: Double?
    public var flashWearPercent: Double?
}

public struct APIPowerPoint: Codable, Sendable, Equatable, Identifiable {
    public var id: Int64 { ts }
    public var ts: Int64
    public var pvKW: Double
    public var gridKW: Double?
    public var loadKW: Double?
    public var samples: Int
    public var date: Date { Date(timeIntervalSince1970: TimeInterval(ts)) }
}

public struct APIEnergy: Codable, Sendable, Equatable, Identifiable {
    public var id: String { period }
    public var period: String
    public var pvKWh: Double
    public var importedKWh: Double
    public var exportedKWh: Double
    public var loadKWh: Double

    public init(period: String, pvKWh: Double, importedKWh: Double, exportedKWh: Double, loadKWh: Double) {
        self.period = period; self.pvKWh = pvKWh; self.importedKWh = importedKWh
        self.exportedKWh = exportedKWh; self.loadKWh = loadKWh
    }
}

public struct APIAlert: Codable, Sendable, Equatable, Identifiable {
    public var id: Int64
    public var code: String
    public var level: String
    public var deviceSerial: String?
    public var params: [String: String]
    public var raisedAt: Int64
    public var resolvedAt: Int64?
}

public struct APIEnergySlot: Codable, Sendable, Equatable {
    public var slot: Int64
    public var pvKWh: Double
    public var importedKWh: Double
    public var exportedKWh: Double
    public var loadKWh: Double
    public init(slot: Int64, pvKWh: Double, importedKWh: Double, exportedKWh: Double, loadKWh: Double) {
        self.slot = slot; self.pvKWh = pvKWh; self.importedKWh = importedKWh
        self.exportedKWh = exportedKWh; self.loadKWh = loadKWh
    }
}
