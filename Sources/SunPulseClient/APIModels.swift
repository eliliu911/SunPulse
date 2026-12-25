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
    /// Build number of the app bundle sunpulsed runs from (≥ 0.11.19; nil outside a bundle).
    public var build: String?
    /// true only from the development demo server (mock gateway).
    public var demo: Bool?
    /// Last hourly summary / retention failure in sunpulsed (≥ 0.11.8); nil when fine.
    public var maintenance: String?
    /// Why sunpulsed cannot read or record alerts now (≥ 0.11.35); nil when it can.
    public var alertError: String?
    /// Connection state machine (sunpulsed ≥ 0.9.1).
    public struct Link: Codable, Sendable, Equatable {
        /// "online", "probing" or "recovering".
        public var state: String
        public var since: Int64?
        public var nextAt: Int64?
        public var interval: Double?
        public var probes: Int?
        public var cap: Double?
        public var rounds: Int?
        public init(state: String, since: Int64? = nil, nextAt: Int64? = nil) { self.state = state; self.since = since; self.nextAt = nextAt }
        public var probing: Bool { state == "probing" }
        public var recovering: Bool { state == "recovering" }
        /// Seconds until the next probe / recovery step.
        public func secondsToNext(now: Date) -> Int? { nextAt.map { max(0, Int($0) - Int(now.timeIntervalSince1970)) } }
    }
    public var link: Link?
    /// Gateway requests since sunpulsed started (sunpulsed ≥ 0.9.1).
    public var requests: Int?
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
    /// PV in the same meter snapshot as grid / load (grid from the 5-minute meters).
    public var snapshotPVKW: Double?
    /// Age of the grid / load reading in seconds.
    public var gridAgeS: Int64?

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
    /// PV for the energy-flow picture: the meter snapshot that grid and load belong to, so the three
    /// flows balance (pv→home + grid→home = load, pv→home + pv→grid = pv). Live PV otherwise.
    public var flowPVKW: Double { snapshotPVKW ?? pvKW }

    /// Both PV and the grid feed the home when load > PV.
    public var flows: (solarToHome: Double, solarToGrid: Double, gridToHome: Double) {
        let pv = max(0, flowPVKW.isFinite ? flowPVKW : 0)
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
    /// sunpulsed ≥ 0.5.2 (live only): CT scale factor and meter model.
    public var ctScaleFactor: Double?
    public var model: String?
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
    /// Heat-sink temperature (°C); nil without a reading or from sunpulsed < 0.8.0.
    public var heatsinkC: Double?
    public var date: Date { Date(timeIntervalSince1970: TimeInterval(ts)) }
}

/// One hourly gateway health record (sunpulsed ≥ 0.11.4; fields missing on some firmware).
public struct APIGatewayHealth: Codable, Sendable, Equatable, Identifiable {
    public var id: Int64 { ts }
    public var ts: Int64
    public var uptimeSeconds: Double?
    public var cpuPercent: Double?
    public var ramPercent: Double?
    public var flashPercent: Double?
    public var flashWearPercent: Double?
    public var softwareVersion: String?
    public var date: Date { Date(timeIntervalSince1970: TimeInterval(ts)) }
    public init(ts: Int64, uptimeSeconds: Double? = nil, cpuPercent: Double? = nil, ramPercent: Double? = nil,
                flashPercent: Double? = nil, flashWearPercent: Double? = nil, softwareVersion: String? = nil) {
        self.ts = ts; self.uptimeSeconds = uptimeSeconds; self.cpuPercent = cpuPercent; self.ramPercent = ramPercent
        self.flashPercent = flashPercent; self.flashWearPercent = flashWearPercent; self.softwareVersion = softwareVersion
    }

    /// Restarts in a series (oldest first): uptime shorter than the previous one plus the time
    /// since it (2 minutes' tolerance). Returns the records that start after a restart.
    public static func restarts(_ rows: [APIGatewayHealth]) -> [APIGatewayHealth] {
        zip(rows, rows.dropFirst()).compactMap { a, b in
            guard let ua = a.uptimeSeconds, let ub = b.uptimeSeconds else { return nil }
            return ub + 120 < ua + Double(b.ts - a.ts) ? b : nil
        }
    }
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
    /// sunpulsed ≥ 0.5.2: gateway serial masked to the last 4 characters.
    public var serialMasked: String?
}

public struct APIPowerPoint: Codable, Sendable, Equatable, Identifiable {
    public var id: Int64 { ts }
    public var ts: Int64
    public var pvKW: Double
    public var gridKW: Double?
    public var loadKW: Double?
    public var samples: Int
    /// As in `APILive` (sunpulsed ≥ 0.11.30).
    public var snapshotPVKW: Double?
    public var gridAgeS: Int64?
    public var date: Date { Date(timeIntervalSince1970: TimeInterval(ts)) }
}

public struct APIEnergy: Codable, Sendable, Equatable, Identifiable {
    public var id: String { period }
    public var period: String
    public var pvKWh: Double
    public var importedKWh: Double
    public var exportedKWh: Double
    public var loadKWh: Double
    /// Days only (sunpulsed ≥ 0.3.0 build 2026-11-23): data window and minutes without data.
    public var dataFrom: Int64?
    public var dataTo: Int64?
    public var missingMinutes: Int?
    public var gapMinutes: Int?
    /// 15 minutes or more of the day without data (late start, outage, early stop).
    public var isPartial: Bool { (missingMinutes ?? 0) >= 15 }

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
    /// pending | active | acknowledged | resolved (older sunpulsed: absent → from resolvedAt).
    public var status: String
    public var startedAt: Int64?
    public var ackedAt: Int64?
    public var mutedUntil: Int64?
    public var muteKind: String?
    public var clearingSince: Int64?
    public var parentID: Int64?
    public var updatedAt: Int64?

    public init(id: Int64, code: String, level: String, deviceSerial: String? = nil, params: [String: String] = [:],
                raisedAt: Int64, resolvedAt: Int64? = nil, status: String? = nil, startedAt: Int64? = nil, ackedAt: Int64? = nil,
                mutedUntil: Int64? = nil, muteKind: String? = nil, clearingSince: Int64? = nil, parentID: Int64? = nil,
                updatedAt: Int64? = nil) {
        self.id = id; self.code = code; self.level = level; self.deviceSerial = deviceSerial; self.params = params
        self.raisedAt = raisedAt; self.resolvedAt = resolvedAt
        self.status = status ?? (resolvedAt == nil ? "active" : "resolved")
        self.startedAt = startedAt; self.ackedAt = ackedAt; self.mutedUntil = mutedUntil; self.muteKind = muteKind
        self.clearingSince = clearingSince; self.parentID = parentID; self.updatedAt = updatedAt
    }

    enum CodingKeys: String, CodingKey {
        case id, code, level, deviceSerial, params, raisedAt, resolvedAt, status, startedAt, ackedAt, mutedUntil, muteKind,
             clearingSince, parentID, updatedAt
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(id: try c.decode(Int64.self, forKey: .id), code: try c.decode(String.self, forKey: .code),
                  level: try c.decode(String.self, forKey: .level),
                  deviceSerial: try c.decodeIfPresent(String.self, forKey: .deviceSerial),
                  params: try c.decodeIfPresent([String: String].self, forKey: .params) ?? [:],
                  raisedAt: try c.decode(Int64.self, forKey: .raisedAt),
                  resolvedAt: try c.decodeIfPresent(Int64.self, forKey: .resolvedAt),
                  status: try c.decodeIfPresent(String.self, forKey: .status),
                  startedAt: try c.decodeIfPresent(Int64.self, forKey: .startedAt),
                  ackedAt: try c.decodeIfPresent(Int64.self, forKey: .ackedAt),
                  mutedUntil: try c.decodeIfPresent(Int64.self, forKey: .mutedUntil),
                  muteKind: try c.decodeIfPresent(String.self, forKey: .muteKind),
                  clearingSince: try c.decodeIfPresent(Int64.self, forKey: .clearingSince),
                  parentID: try c.decodeIfPresent(Int64.self, forKey: .parentID),
                  updatedAt: try c.decodeIfPresent(Int64.self, forKey: .updatedAt))
    }

    public var isOpen: Bool { resolvedAt == nil }
    public var isPending: Bool { status == "pending" }
    public var isAcknowledged: Bool { ackedAt != nil || status == "acknowledged" }
    /// Reminders muted at `now` (still listed).
    public func isMuted(at now: Date) -> Bool {
        if muteKind == "recovery" { return isOpen }
        guard let u = mutedUntil else { return false }
        return Double(u) > now.timeIntervalSince1970
    }
    /// When the condition began (older rows: when the alert opened).
    public var start: Int64 { startedAt ?? raisedAt }
    /// Whole minutes from start to recovery (or `now` while open).
    public func minutes(now: Date) -> Int {
        Int(max(0, Double(resolvedAt ?? Int64(now.timeIntervalSince1970)) - Double(start)) / 60)
    }
}

public struct APIAlertRule: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var category: String
    public var level: String
    public var on: Bool
    public var min: Double?
    public var value: Double?
    public var unit: String?
    public var defaultOn: Bool
    public var defaultMin: Double?
    public var defaultValue: Double?
    public var daytimeOnly: Bool
    public var availableFrom: String?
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

public struct APIEnergyGap: Codable, Sendable, Equatable {
    public var from: Int64
    public var to: Int64
    public var pvKWh: Double
    public var importedKWh: Double
    public var exportedKWh: Double
    public init(from: Int64, to: Int64, pvKWh: Double, importedKWh: Double, exportedKWh: Double) {
        self.from = from; self.to = to; self.pvKWh = pvKWh; self.importedKWh = importedKWh; self.exportedKWh = exportedKWh
    }
    public var start: Date { Date(timeIntervalSince1970: TimeInterval(from)) }
    public var end: Date { Date(timeIntervalSince1970: TimeInterval(to)) }
    /// Does the gap cover any part of [hourStart, hourStart + 1 h)?
    public func overlaps(hourStart: Date) -> Bool { start < hourStart.addingTimeInterval(3600) && end > hourStart }
}

/// /panels/assignment — a suggestion; the app asks the user before assigning anything.
public struct APIAssignment: Codable, Sendable, Equatable {
    public struct Panel: Codable, Sendable, Equatable {
        public var serial: String
        public var arrayID: Int64?
        /// high | medium | low
        public var confidence: String
        public var cost: Double
        public var bestAlone: Int64?
    }
    public struct ArrayFit: Codable, Sendable, Equatable {
        public var id: Int64
        public var azimuth: Double
        public var usedAlternate: Bool
        public var costPrimary: Double?
        public var costAlternate: Double?
    }
    public struct Cluster: Codable, Sendable, Equatable {
        /// morning | noon | afternoon
        public var cluster: String
        public var serials: [String]
        public var confidence: String
        public var balance: Double
    }
    /// ready | needsFullDay | notClear | noGeometry | noData
    public var status: String
    public var day: String?
    public var clearness: Double?
    public var locationEstimated: Bool
    public var arrays: [ArrayFit]
    public var panels: [Panel]
    public var clusters: [Cluster]
    public init(status: String, day: String? = nil, clearness: Double? = nil, locationEstimated: Bool = false,
                arrays: [ArrayFit] = [], panels: [Panel] = [], clusters: [Cluster] = []) {
        self.status = status; self.day = day; self.clearness = clearness; self.locationEstimated = locationEstimated
        self.arrays = arrays; self.panels = panels; self.clusters = clusters
    }
}

/// GET /history (sunpulsed ≥ 0.6.0): one period of the History page.
public struct APIHistory: Codable, Sendable, Equatable {
    public struct Totals: Codable, Sendable, Equatable {
        public var pvKWh: Double
        public var importedKWh: Double
        public var exportedKWh: Double
        public var loadKWh: Double { max(0, pvKWh + importedKWh - exportedKWh) }
        public init(pvKWh: Double, importedKWh: Double, exportedKWh: Double) {
            self.pvKWh = pvKWh; self.importedKWh = importedKWh; self.exportedKWh = exportedKWh
        }
    }
    public struct Comparison: Codable, Sendable, Equatable {
        public var current: Totals
        public var previous: Totals
        public var previousStart: String
    }
    public struct ExpectedDay: Codable, Sendable, Equatable { public var day: String; public var kWh: Double }
    public struct PanelEnergy: Codable, Sendable, Equatable { public var serial: String; public var kWh: Double; public var groupID: Int64? }

    public var period: String
    public var start: String
    public var end: String
    public var totals: APIEnergy
    public var daysWithData: Int
    public var partialDays: Int
    public var completeTotals: Totals
    public var comparison: Comparison?
    public var peakKW: Double?
    public var peakTs: Int64?
    public var bestDay: APIEnergy?
    public var rows: [APIEnergy]
    public var slots: [APIEnergySlot]
    public var power: [APIPowerPoint]
    public var panels: [PanelEnergy]
    public var gaps: [APIEnergyGap]
    public var expected: [ExpectedDay]
}
