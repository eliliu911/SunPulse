import Foundation
import Observation
import ServiceManagement
import SunPulseClient
import SunPulseKit

enum NavSection: String, CaseIterable, Identifiable, Hashable {
    case overview, panels, history, alerts, gateway, settings
    var id: String { rawValue }
}

/// The single appearance setting (`@AppStorage("appearance")`): system / light / dark.
enum Appearance: String, CaseIterable, Identifiable {
    case system, light, dark
    var id: String { rawValue }
    static let storageKey = "appearance"
}

@MainActor @Observable
final class AppModel {
    enum Connection: Equatable { case connecting, online, gatewayOffline, daemonStopped, noToken, unauthorized }

    // Live state
    var connection: Connection = .connecting
    var status: APIStatus?
    var live: APILive?
    var meters: [APIMeter] = []
    var inverters: [APIInverter] = []
    var gateway: APIGateway?
    var alerts: [APIAlert] = []
    var today: APIEnergy?
    var yesterdaySameTime: HourTotals?
    var todayPower: [APIPowerPoint] = []
    var todayHours: [HourEnergy] = []
    var lastUpdate: Date?
    /// Recent live-poll round trips (ms), newest last.
    var latencyHistory: [Double] = []

    // Navigation / timeline
    var section: NavSection = .overview
    var selectedPanel: String?
    /// nil = live; otherwise the moment of today being replayed.
    var replayTime: Date?
    var isPlaying = false
    /// Main window visible (not minimised / hidden / fully covered): animations run only then.
    var windowVisible = true
    /// Menu bar popover open.
    var popoverVisible = false
    /// Set by the "enter the password" banner: Settings focuses the password field.
    var focusPassword = false

    // Settings (UserDefaults)
    var apiAddress: String { didSet { defaults.set(apiAddress, forKey: "apiAddress"); token = nil } }
    var ratedKW: Double { didSet { defaults.set(ratedKW, forKey: "ratedKW") } }
    var refreshSeconds: Double { didSet { defaults.set(refreshSeconds, forKey: "refreshSeconds"); restart() } }
    var panelLowPercent: Double { didSet { defaults.set(panelLowPercent, forKey: "panelLowPercent") } }
    /// Site location for sunrise / sunset (degrees, rounded to 2 decimals ≈ 1 km); nil = not set.
    /// Mirrored into config.json so sunpulsed uses the same day / night for panel status.
    var latitude: Double? { didSet { storeCoordinate(\.latitude, "latitude", latitude, limit: 90) } }
    var longitude: Double? { didSet { storeCoordinate(\.longitude, "longitude", longitude, limit: 180) } }
    /// Panels (in label order) on the first roof; nil = split in half until configured.
    var firstRoofCount: Int? { didSet { defaults.set(firstRoofCount, forKey: "firstRoofCount") } }

    @ObservationIgnored private let defaults = UserDefaults.standard
    @ObservationIgnored private var token: String?
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var player: Task<Void, Never>?
    @ObservationIgnored private var lastSlow = Date.distantPast

    struct HourTotals: Equatable { var imported: Double; var exported: Double; var pv: Double }

    init() {
        apiAddress = Self.savedSetting("apiAddress") ?? "http://127.0.0.1:8787"
        ratedKW = defaults.object(forKey: "ratedKW") as? Double ?? 6.0
        refreshSeconds = defaults.object(forKey: "refreshSeconds") as? Double ?? 10
        panelLowPercent = defaults.object(forKey: "panelLowPercent") as? Double ?? 40
        firstRoofCount = defaults.object(forKey: "firstRoofCount") as? Int
        latitude = defaults.object(forKey: "latitude") as? Double
        longitude = defaults.object(forKey: "longitude") as? Double
        // Earlier builds stored one "lat, lon" string.
        if latitude == nil, let old = defaults.string(forKey: "location"), let c = Self.parseLocation(old) {
            latitude = Self.round2(c.lat); longitude = Self.round2(c.lon)
            defaults.set(latitude, forKey: "latitude"); defaults.set(longitude, forKey: "longitude")
            defaults.removeObject(forKey: "location")
        }
        if let s = defaults.string(forKey: "SunPulseSection"), let sec = NavSection(rawValue: s) { section = sec }
    }

    /// A saved user setting. Release builds ignore command-line / environment overrides
    /// (`-apiAddress …` lands in the argument domain), so the address only ever comes from Settings.
    static func savedSetting(_ key: String) -> String? {
        #if DEBUG || SUNPULSE_DEV
        return UserDefaults.standard.string(forKey: key)
        #else
        guard let id = Bundle.main.bundleIdentifier else { return UserDefaults.standard.string(forKey: key) }
        return UserDefaults.standard.persistentDomain(forName: id)?[key] as? String
        #endif
    }

    /// Data is not from the user's own sunpulsed: a demo server, or an address other than the saved one.
    var isDemoData: Bool {
        if status?.demo == true { return true }
        let saved = Self.savedSetting("apiAddress") ?? "http://127.0.0.1:8787"
        return apiAddress != saved
    }

    // MARK: Derived

    var coordinate: (lat: Double, lon: Double)? {
        guard let latitude, let longitude else { return nil }
        return (latitude, longitude)
    }

    static func round2(_ v: Double) -> Double { (v * 100).rounded() / 100 }

    private func storeCoordinate(_ path: ReferenceWritableKeyPath<AppModel, Double?>, _ key: String, _ v: Double?, limit: Double) {
        if let v, (!v.isFinite || abs(v) > limit) { self[keyPath: path] = nil; return }
        if let v, Self.round2(v) != v { self[keyPath: path] = Self.round2(v); return } // re-enters with the rounded value
        defaults.set(v, forKey: key)
        try? writeConfig(key, v ?? NSNull())
    }

    /// Day / night now (moon icon, no pulse at night). Location → sun elevation; else PV threshold.
    func dayPhase(at date: Date = Date()) -> DayPhase {
        DayPhase.current(at: date, latitude: latitude, longitude: longitude,
                         pvKW: live?.pvKW, ratedKW: ratedKW)
    }

    /// Today's sunrise / sunset; nil without a location.
    func solarDay(for date: Date = Date()) -> SolarClock.Day? {
        coordinate.map { SolarClock.day(for: date, latitude: $0.lat, longitude: $0.lon, timeZone: .current) }
    }

    /// "夜间 · 日出 06:41" (sunrise only with a location).
    func nightCaption(at date: Date = Date()) -> String {
        guard let r = nextSunrise(after: date) else { return L("flow.night") }
        return String(format: L("flow.nightSunrise"), Clock.hm(r))
    }

    func nextSunrise(after date: Date = Date()) -> Date? {
        coordinate.flatMap { DayPhase.nextSunrise(after: date, latitude: $0.lat, longitude: $0.lon) }
    }

    static func parseLocation(_ s: String) -> (lat: Double, lon: Double)? {
        let parts = s.split(whereSeparator: { $0 == "," || $0 == " " || $0 == "，" }).compactMap { Double($0) }
        guard parts.count == 2, abs(parts[0]) <= 90, abs(parts[1]) <= 180 else { return nil }
        return (parts[0], parts[1])
    }


    var unresolvedAlerts: Int { alerts.filter { $0.resolvedAt == nil }.count }
    var isLive: Bool { replayTime == nil }
    var dayString: String { LocalDay.string(Date()) }

    /// Everything the overview shows, for the selected moment.
    var snapshot: DaySnapshot {
        let t = replayTime ?? Date()
        var s = Replay.snapshot(at: t, points: todayPower, hours: todayHours, live: isLive ? live : nil, day: dayString)
        if isLive, let today { s.totals = today } // exact counters in live mode
        return s
    }

    var panelSummary: PanelSummary {
        PanelSummary(inverters: inverters, now: Date(), lowPercent: panelLowPercent, firstGroupCount: firstRoofCount)
    }

    /// Timeline sun arc: astronomical sunrise / sunset at the configured location; else the PV
    /// curve's start / end; else an estimate around the time zone's mean solar noon (dashed).
    var sunWindow: (rise: Date, set: Date, estimated: Bool) {
        let start = LocalDay.start(Date())
        if let d = solarDay() {
            switch d.kind {
            case .normal: if let r = d.sunrise, let s = d.sunset { return (r, s, false) }
            case .midnightSun: return (start, start.addingTimeInterval(86_400), false)
            case .polarNight: return (d.solarNoon, d.solarNoon, false)
            }
        }
        if let w = Replay.solarWindow(todayPower) { return (w.rise, w.set, false) }
        let tz = TimeZone.current
        let noon = start.addingTimeInterval(12 * 3600 + tz.daylightSavingTimeOffset(for: start))
        return (noon.addingTimeInterval(-5.25 * 3600), noon.addingTimeInterval(5.25 * 3600), true)
    }

    var pvsHost: String { readPVSHost() }
    /// Host without scheme or trailing slash, for the toolbar chip.
    var pvsHostShort: String { URL(string: pvsHost)?.host ?? pvsHost }

    var databaseSize: Int64? {
        let dir = AppModel.configURL.deletingLastPathComponent()
        let sizes = ["sunpulse.sqlite", "sunpulse.sqlite-wal"].compactMap {
            (try? FileManager.default.attributesOfItem(atPath: dir.appendingPathComponent($0).path)[.size]) as? NSNumber
        }
        return sizes.isEmpty ? nil : sizes.reduce(0) { $0 + $1.int64Value }
    }

    // MARK: Polling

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
            let newLive = try await c.live()
            if let l = newLive, l != live, let ms = l.latencyMs {
                latencyHistory.append(Double(ms))
                if latencyHistory.count > 60 { latencyHistory.removeFirst(latencyHistory.count - 60) }
            }
            live = newLive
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
        let start = LocalDay.start(now)
        let yStart = Calendar.current.date(byAdding: .day, value: -1, to: start)!
        today = (try? await c.energy(period: "day", from: dayString))?.first { $0.period == dayString }
            ?? APIEnergy(period: dayString, pvKWh: 0, importedKWh: 0, exportedKWh: 0, loadKWh: 0)
        todayPower = (try? await c.power(from: start, to: now.addingTimeInterval(60), step: 300)) ?? todayPower
        if let slots = try? await c.energySlots(from: yStart, to: now.addingTimeInterval(60)) {
            let todaySlots = slots.filter { $0.slot >= Int64(start.timeIntervalSince1970) }
            todayHours = Hourly.fromSlots(todaySlots)
            let sameTime = Int64(now.addingTimeInterval(-86_400).timeIntervalSince1970)
            let ySlots = slots.filter { $0.slot < Int64(start.timeIntervalSince1970) && $0.slot <= sameTime }
            yesterdaySameTime = ySlots.isEmpty ? nil : HourTotals(imported: ySlots.reduce(0) { $0 + $1.importedKWh },
                                                                  exported: ySlots.reduce(0) { $0 + $1.exportedKWh },
                                                                  pv: ySlots.reduce(0) { $0 + $1.pvKWh })
        } else {
            todayHours = Hourly.estimate(from: todayPower, step: 300) // older sunpulsed without slots
        }
        inverters = (try? await c.inverters()) ?? inverters
        meters = (try? await c.meters()) ?? meters
        gateway = (try? await c.gateway()) ?? gateway
        alerts = (try? await c.alerts()) ?? alerts
    }

    func refreshAll() async { await refreshFast(); lastSlow = .distantPast; await refreshSlow() }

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

    struct PanelDetail: Equatable {
        var today: [APIInverterPoint] = []
        var median: [APIInverterPoint] = []
        var daily: [APIPanelDay] = []
    }

    /// Today's curve (vs the array median) and the last 7 days of energy for one panel.
    func panelDetail(serial: String) async -> PanelDetail {
        let c = client(), now = Date(), start = LocalDay.start(now)
        let weekStart = Calendar.current.date(byAdding: .day, value: -6, to: start)!
        let end = now.addingTimeInterval(60)
        let median = (try? await c.inverterMedian(from: start, to: end)) ?? []
        if let h = try? await c.panelHistory(serial: serial, from: weekStart, to: end) {
            return PanelDetail(today: h.power.filter { $0.date >= start }, median: median, daily: h.daily)
        }
        // Older sunpulsed: curve only.
        let p = (try? await c.inverterHistory(serial: serial, from: start, to: end)) ?? []
        return PanelDetail(today: p, median: median, daily: [])
    }

    // MARK: Timeline

    func scrub(to time: Date) {
        player?.cancel(); isPlaying = false
        let now = Date()
        replayTime = time >= now.addingTimeInterval(-60) ? nil : max(LocalDay.start(now), time)
    }

    func backToLive() { player?.cancel(); isPlaying = false; replayTime = nil }

    /// Plays today from 00:00 to now in about 8 seconds.
    func togglePlay() {
        if isPlaying { player?.cancel(); isPlaying = false; return }
        let start = LocalDay.start(Date())
        let total = Date().timeIntervalSince(start)
        isPlaying = true
        replayTime = start
        player = Task { [weak self] in
            let frames = 240.0
            for i in 1...Int(frames) {
                try? await Task.sleep(nanoseconds: 33_000_000)
                guard let self, !Task.isCancelled else { return }
                self.replayTime = start.addingTimeInterval(total * Double(i) / frames)
            }
            guard let self, !Task.isCancelled else { return }
            self.isPlaying = false
            self.replayTime = nil
        }
    }

    // MARK: Alerts

    func alertMessage(_ a: APIAlert) -> String {
        guard let code = AlertEvent.Code(rawValue: a.code) else { return a.code }
        return AlertEvent(code: code, level: AlertEvent.Level(rawValue: a.level) ?? .info,
                          deviceSerial: a.deviceSerial, params: a.params).message(locale: uiLocale)
    }

    // MARK: sunpulsed config.json (host, panel threshold)

    static var configURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("SunPulse/config.json")
    }

    private func readConfig() -> [String: Any] {
        (try? Data(contentsOf: Self.configURL)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
    }

    func readPVSHost() -> String { readConfig()["host"] as? String ?? "" }

    /// Updates one key; sunpulsed must be restarted to use it.
    func writeConfig(_ key: String, _ value: Any) throws {
        var obj = readConfig()
        if value is NSNull { obj.removeValue(forKey: key) } else { obj[key] = value }
        try FileManager.default.createDirectory(at: Self.configURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]).write(to: Self.configURL)
    }

    // MARK: Login item

    var launchAtLogin: Bool {
        get { SMAppService.mainApp.status == .enabled }
        set {
            do { if newValue { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } }
            catch { NSLog("SunPulse login item: \(error)") }
        }
    }
}
