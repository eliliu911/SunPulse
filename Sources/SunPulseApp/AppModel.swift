import Foundation
import Observation
import ServiceManagement
import SunPulseClient
import SunPulseKit
import SunPulseStore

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
    /// Hourly gateway health records, last 7 days (Gateway page).
    var gatewayHealth: [APIGatewayHealth] = []
    private var lastHealth = Date.distantPast
    var alerts: [APIAlert] = []
    var today: APIEnergy?
    /// Slots and outages of yesterday and today, up to `energyUntil`, for the comparison with yesterday.
    private var twoDaySlots: [APIEnergySlot] = []
    private var twoDayGaps: [APIEnergyGap] = []
    private var yesterdayFrom: Date?
    private var energyUntil = Date.distantPast
    var todayPower: [APIPowerPoint] = []
    /// Today's 15-minute energy; nil when sunpulsed does not provide it.
    var todaySlots: [APIEnergySlot]? = []
    /// Today's 15-minute energy per panel, for the shares in the replay (sunpulsed adds to it once an
    /// hour, so every 10 minutes is enough; empty with an older sunpulsed).
    var todayPanelSlots: [String: [APIInverterSlot]] = [:]
    @ObservationIgnored private var lastPanelSlots = Date.distantPast
    /// Today's 5-minute power per panel, loaded while the overview is in the replay.
    var todayPanelCurves: [String: [APIInverterPoint]] = [:]
    /// Data gaps today (energy known only in total) — hourly bars mark these hours as missing.
    var todayGaps: [APIEnergyGap] = []
    /// Set by the update note: Settings scrolls to About › What's new.
    var scrollToAbout = false
    /// Suggested panel → array assignment (refreshed every 10 minutes; nil = older sunpulsed).
    var assignment: APIAssignment?
    @ObservationIgnored private var lastAssignment = Date.distantPast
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
    /// Liquid Glass: the main window is being moved or live-resized (animations pause meanwhile).
    var windowMoving = false
    /// Animations run only while the window is visible and not being dragged / resized.
    var animating: Bool { windowVisible && !windowMoving }
    /// Menu bar popover open.
    var popoverVisible = false
    /// Set by the "enter the password" banner: Settings focuses the password field.
    var focusPassword = false

    // Site settings: stored in the shared database (SiteStore); these mirror it for the UI.
    @ObservationIgnored let site = SiteStore.shared
    /// Last failed settings read / write (SiteStore.lastError), mirrored so views can show it.
    var siteError: String?
    typealias Key = SiteSettings.Key
    /// The local API address (port from settings). Development builds may override it.
    var apiAddress: String { didSet { token = nil } }
    /// Rated power as entered; nil = not set (an estimate from the highest PV seen is used).
    var ratedSetting: Double? { didSet { site.set(Key.ratedKW, ratedSetting.flatMap { $0 > 0 ? SiteSettings.text($0) : nil }) } }
    var observedMaxKW: Double?
    var ratedKW: Double { SiteSettings.effectiveRatedKW(setting: ratedSetting, observedMaxKW: observedMaxKW).kW }
    var ratedIsEstimate: Bool { ratedSetting == nil }
    var refreshSeconds: Double { didSet { site.set(Key.refreshSeconds, SiteSettings.text(refreshSeconds)); restart() } }
    /// The panel-low rule's threshold (Settings › 预警).
    var panelLowPercent: Double
    /// The house's measured rotation (Settings table, from a site seed); the roof view turns by it.
    var roofAzimuthOffset: Double = 0
    /// The hot-spot rule's threshold (°C above same-facing peers). One source for the roof view
    /// and the alert: the `panel.hotspot` rule JSON. The older `panels.hotspotDeltaC` key only seeds
    /// it and is cleared on the first write, so a later "reset rules" goes back to the default.
    var hotspotDeltaC: Double {
        didSet {
            guard hotspotDeltaC != oldValue else { return }
            let rule = AlertRule.rule(.panelHotspot)
            var c = site.settings.alertRule(.panelHotspot)
            guard c.value != hotspotDeltaC else { return }
            c.value = hotspotDeltaC
            site.set([AlertRuleConfig.key(.panelHotspot): SiteSettings.alertRuleJSON(c.clamped(for: rule)),
                      Key.hotspotDeltaC: nil])
        }
    }
    /// Icon-only sidebar (View › 紧凑侧边栏, ⌃⌘S); stored in the settings table.
    var sidebarCompact = false {
        didSet { if sidebarCompact != oldValue { site.set(Key.sidebarCompact, sidebarCompact ? "1" : nil) } }
    }
    /// Site location for sunrise / sunset (degrees, rounded to 2 decimals ≈ 1 km); nil = not set.
    var latitude: Double? { didSet { storeCoordinate(\.latitude, Key.latitude, latitude, limit: 90) } }
    var longitude: Double? { didSet { storeCoordinate(\.longitude, Key.longitude, longitude, limit: 180) } }
    /// Gateway address and account (password: 0600 file, never in the database).
    var deviceHost: String { site.settings.host ?? "" }
    /// User-defined panel groups (none = one implicit "all panels" group).
    var panelGroups: [PanelGroup] = []
    /// Roof hologram: the drawn roof and each panel's array / probabilities (nil / empty until imported).
    var roofLayout: RoofLayout?
    var orientations: [PanelOrientation] = []
    /// First-run setup needed: no gateway address or no password.
    /// First run: no device configured in the settings table, and nothing is answering already
    /// (an older install whose daemon still runs from config.json is not asked again).
    var needsOnboarding: Bool {
        #if DEBUG || SUNPULSE_DEV
        if UserDefaults.standard.string(forKey: "SunPulseSimulateLink") != nil { return false }
        #endif
        return !site.settings.isConfigured && !isDemoData && connection != .online && connection != .connecting
    }

    @ObservationIgnored private let defaults = UserDefaults.standard
    @ObservationIgnored private var token: String?
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var player: Task<Void, Never>?
    @ObservationIgnored private var lastSlow = Date.distantPast


    init() {
        site.importAppDefaultsOnce()
        site.loadPrefsIntoDefaults()
        let st = site.settings
        #if DEBUG || SUNPULSE_DEV
        apiAddress = UserDefaults.standard.string(forKey: "apiAddress") ?? "http://127.0.0.1:\(st.apiPort)"
        #else
        apiAddress = "http://127.0.0.1:\(st.apiPort)"
        #endif
        ratedSetting = st.ratedKW
        refreshSeconds = st.refreshSeconds
        panelLowPercent = st.panelLowPercent
        hotspotDeltaC = st.hotspotDeltaC
        roofAzimuthOffset = st.roofAzimuthOffset
        sidebarCompact = st.bool(Key.sidebarCompact) ?? false
        latitude = st.latitude
        longitude = st.longitude
        panelGroups = site.groups
        site.importRoofSeedsIfNeeded()
        roofLayout = site.roofLayout; orientations = site.orientations
        observedMaxKW = site.observedMaxKW()
        if let s = defaults.string(forKey: "SunPulseSection"), let sec = NavSection(rawValue: s) { section = sec }
        syncSiteZone()
    }

    /// The site's zone as views see it (observable, injected as the environment's time zone).
    private(set) var siteZone: TimeZone = NSTimeZone.system

    /// Days, hours and clock times everywhere follow the site's zone (as sunpulsed's do).
    private func syncSiteZone() {
        let z = siteTimeZone
        LocalDay.use(z)
        if siteZone.identifier != z.identifier { siteZone = z }
    }

    /// Picks up changes written elsewhere (another window, onboarding, sunpulsed's flags).
    func reloadSite(force: Bool = false) {
        let prevHost = site.settings.host
        guard site.reload(force: force) else { site.savePrefsFromDefaults(); return }
        let st = site.settings
        syncSiteZone()
        if ratedSetting != st.ratedKW { ratedSetting = st.ratedKW }
        if latitude != st.latitude { latitude = st.latitude }
        if longitude != st.longitude { longitude = st.longitude }
        if panelLowPercent != st.panelLowPercent { panelLowPercent = st.panelLowPercent }
        if hotspotDeltaC != st.hotspotDeltaC { hotspotDeltaC = st.hotspotDeltaC }
        if roofAzimuthOffset != st.roofAzimuthOffset { roofAzimuthOffset = st.roofAzimuthOffset }
        if refreshSeconds != st.refreshSeconds { refreshSeconds = st.refreshSeconds }
        let compact = st.bool(Key.sidebarCompact) ?? false
        if sidebarCompact != compact { sidebarCompact = compact }
        panelGroups = site.groups
        if roofLayout != site.roofLayout { roofLayout = site.roofLayout }
        if orientations != site.orientations { orientations = site.orientations }
        if prevHost != st.host { siteRevision += 1 }
    }
    /// Bumped when the device address changes (views showing it refresh).
    var siteRevision = 0

    /// Data is not from the user's own sunpulsed: a demo server, or an address other than the saved one.
    var isDemoData: Bool {
        if status?.demo == true { return true }
        return apiAddress != "http://127.0.0.1:\(site.settings.apiPort)"
    }

    // MARK: Derived

    var coordinate: (lat: Double, lon: Double)? {
        guard let latitude, let longitude else { return nil }
        return (latitude, longitude)
    }

    /// Stored to 4 decimals (about 10 m), enough for the sun; Settings shows 2.
    static func round4(_ v: Double) -> Double { (v * 10_000).rounded() / 10_000 }

    /// Coordinates from the city list / current location / manual entry, with where they came from.
    func setLocation(latitude lat: Double?, longitude lon: Double?, source: String, city: String? = nil) {
        latitude = lat.map(Self.round4)
        longitude = lon.map(Self.round4)
        site.set([Key.locationSource: (lat == nil && lon == nil) ? nil : source, Key.locationCity: city])
    }

    /// A city sets the coordinates and its time zone.
    func setLocation(city c: City) {
        let name = uiIsEnglish ? c.nameEN : c.nameZH
        setLocation(latitude: c.latitude, longitude: c.longitude, source: "city", city: name)
        setTimeZone(c.timeZone == NSTimeZone.system.identifier ? nil : c.timeZone)
    }

    func clearLocation() { setLocation(latitude: nil, longitude: nil, source: "manual") }

    /// nil = follow the system time zone. sunpulsed restarts itself for a new zone (local days).
    func setTimeZone(_ id: String?) {
        guard site.settings[Key.timeZone] != id else { return }
        site.set(Key.timeZone, id)
        syncSiteZone()
    }

    private func storeCoordinate(_ path: ReferenceWritableKeyPath<AppModel, Double?>, _ key: String, _ v: Double?, limit: Double) {
        if let v, (!v.isFinite || abs(v) > limit) { self[keyPath: path] = nil; return }
        if let v, Self.round4(v) != v { self[keyPath: path] = Self.round4(v); return } // re-enters with the rounded value
        let text = v.map(SiteSettings.coordinateText)
        guard site.settings[key] != text else { return } // unchanged: never rewrite (or clear) the stored value
        site.set(key, text)
    }

    /// Where the sun is computed from: the configured location, else the time zone's
    /// representative city ("按时区估算"). Never the power curve.
    var location: SiteLocation { SiteLocation.resolve(latitude: latitude, longitude: longitude, timeZone: siteTimeZone) }

    /// The site's time zone (Settings › 位置), else the Mac's.
    var siteTimeZone: TimeZone { site.settings[SiteSettings.Key.timeZone].flatMap(TimeZone.init(identifier:)) ?? NSTimeZone.system }

    /// Day / night (moon icon, no pulse at night): solar elevation at `location`; a producing array
    /// (PV ≥ 0.05 kW) is never night. PV for other moments comes from today's curve.
    func dayPhase(at date: Date = Date()) -> DayPhase {
        let pv: Double? = abs(date.timeIntervalSinceNow) < 120 ? live?.pvKW
            : todayPower.min(by: { abs($0.date.timeIntervalSince(date)) < abs($1.date.timeIntervalSince(date)) })
                .flatMap { abs($0.date.timeIntervalSince(date)) < 900 ? $0.pvKW : nil }
        let loc = location
        return DayPhase.current(at: date, latitude: loc.latitude, longitude: loc.longitude, timeZone: siteTimeZone,
                                pvKW: pv, ratedKW: ratedKW)
    }

    /// Today's sunrise / sunset at `location` (set or estimated).
    func solarDay(for date: Date = Date()) -> SolarClock.Day? {
        let loc = location
        return SolarClock.day(for: date, latitude: loc.latitude, longitude: loc.longitude, timeZone: siteTimeZone)
    }

    /// "夜间 · 日出 06:41" (sunrise only with a location).
    func nightCaption(at date: Date = Date()) -> String {
        guard let r = nextSunrise(after: date) else { return L("flow.night") }
        return String(format: L("flow.nightSunrise"), Clock.hm(r))
    }

    func nextSunrise(after date: Date = Date()) -> Date? {
        let loc = location
        return DayPhase.nextSunrise(after: date, latitude: loc.latitude, longitude: loc.longitude, timeZone: siteTimeZone)
    }

    static func parseLocation(_ s: String) -> (lat: Double, lon: Double)? {
        let parts = s.split(whereSeparator: { $0 == "," || $0 == " " || $0 == "，" }).compactMap { Double($0) }
        guard parts.count == 2, abs(parts[0]) <= 90, abs(parts[1]) <= 180 else { return nil }
        return (parts[0], parts[1])
    }


    var unresolvedAlerts: Int { alerts.filter { $0.resolvedAt == nil && $0.parentID == nil }.count }
    var isLive: Bool { replayTime == nil }
    var dayString: String { LocalDay.string(Date()) }

    /// Everything the overview shows, for the selected moment.
    var snapshot: DaySnapshot {
        let t = replayTime ?? Date()
        var s = Replay.snapshot(at: t, points: todayPower, slots: todaySlots, gaps: todayGaps,
                                live: isLive ? live : nil, day: dayString)
        if isLive, let today { s.totals = today } // exact counters in live mode
        return s
    }

    /// Yesterday's solar energy up to the overview's time of day, and today's change against it.
    var yesterdaySolar: (kWh: Double, change: Double?)? {
        Replay.yesterday(at: replayTime ?? Date(), slots: twoDaySlots, gaps: twoDayGaps, recordedFrom: yesterdayFrom, until: energyUntil)
    }

    var panelSummary: PanelSummary {
        PanelSummary(inverters: inverters, now: Date(), lowPercent: panelLowPercent)
    }

    /// The panels at the overview's moment: live, or as they were at `replayTime`. Until the curves
    /// have arrived (a moment after the replay starts) the live ones.
    var shownPanelSummary: PanelSummary {
        guard let t = replayTime, !todayPanelCurves.isEmpty else { return panelSummary }
        let facings = panelFacings
        let groups = Dictionary(panelGroups.map { (String($0.id), $0) }, uniquingKeysWith: { a, _ in a })
        var keys: [String: String] = [:]
        for i in inverters {
            // As sunpulsed: the facing on the roof plan, else the group's, else the group itself.
            if let f = facings[i.serial] { keys[i.serial] = "f\(f.rawValue)" }
            else if let g = i.roof.flatMap({ groups[$0] }) {
                keys[i.serial] = g.azimuth.flatMap { PanelOrientation.Facing(azimuth: $0) }.map { "f\($0.rawValue)" } ?? "g\(g.id)"
            }
        }
        let loc = location
        return PanelSummary.replay(at: t, inverters: inverters, curves: todayPanelCurves, energy: panelEnergy(at: t), power: todayPower,
                                   sunElevation: SolarClock.elevation(at: t, latitude: loc.latitude, longitude: loc.longitude),
                                   ratedKW: ratedKW, keys: keys, lowPercent: panelLowPercent,
                                   silentAfter: site.settings.panelAlertMinutes * 60)
    }

    /// Each panel's energy today up to `time` (nil: now, its counter). The counter of a panel that
    /// has not reported today is yesterday's: nothing.
    func panelEnergy(at time: Date?) -> [String: Double] {
        let today = Int64(LocalDay.start(Date()).timeIntervalSince1970)
        let counters = Dictionary(inverters.map { ($0.serial, $0.ts >= today ? ($0.todayKWh ?? 0) : 0) }, uniquingKeysWith: { a, _ in a })
        return time.map { Replay.panelEnergy(at: $0, slots: todayPanelSlots, counters: counters) } ?? counters
    }

    /// Every panel's 5-minute curve over [start, end), fetched concurrently off the main actor.
    func panelCurves(from start: Date, to end: Date) async -> [String: [APIInverterPoint]] {
        let serials = inverters.map(\.serial)
        let c = client()
        return await withTaskGroup(of: (String, [APIInverterPoint]).self) { g in
            for s in serials { g.addTask { (s, (try? await c.inverterHistory(serial: s, from: start, to: end)) ?? []) } }
            var out: [String: [APIInverterPoint]] = [:]
            for await (s, p) in g { out[s] = p }
            return out
        }
    }

    /// While the overview is in the replay: today's curves now and every 5 minutes.
    func keepPanelCurves() async {
        while !isLive, !Task.isCancelled {
            let c = await panelCurves(from: LocalDay.start(Date()), to: Date().addingTimeInterval(60))
            guard !Task.isCancelled else { return }
            let loaded = c.contains { !$0.value.isEmpty }
            if loaded { todayPanelCurves = c }
            // Until the panel list has arrived, try again soon.
            try? await Task.sleep(nanoseconds: loaded ? 300_000_000_000 : 3_000_000_000)
        }
    }

    /// Timeline sun arc: astronomical sunrise / sunset at `location` (dashed when estimated from
    /// the time zone). Never derived from the power curve (an outage would move the sun).
    var sunWindow: (rise: Date, set: Date, estimated: Bool) { sunWindow(for: Date()) }

    /// The same for the local day containing `date` (the roof replay of a past day).
    func sunWindow(for date: Date) -> (rise: Date, set: Date, estimated: Bool) {
        let start = LocalDay.start(date)
        let est = location.estimated
        if let d = solarDay(for: start.addingTimeInterval(12 * 3600)) {
            switch d.kind {
            case .normal: if let r = d.sunrise, let s = d.sunset { return (r, s, est) }
            case .midnightSun: return (start, start.addingTimeInterval(86_400), est)
            case .polarNight: return (d.solarNoon, d.solarNoon, est)
            }
        }
        let noon = start.addingTimeInterval(12 * 3600)
        return (noon.addingTimeInterval(-6 * 3600), noon.addingTimeInterval(6 * 3600), true)
    }

    var pvsHost: String { deviceHost }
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
        NotificationCenter.default.addObserver(forName: .sunPulseOpenAlerts, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.section = .alerts }
        }
        #if DEBUG || SUNPULSE_DEV
        // `-SunPulseReplayAt 10.5`: the overview opens replaying 10:30 of today (for screenshots).
        let hour = UserDefaults.standard.double(forKey: "SunPulseReplayAt")
        if hour > 0 { replayTime = min(Date(), LocalDay.start(Date()).addingTimeInterval(hour * 3600)) }
        #endif
        loop = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.refreshFast()
                if self.siteError != self.site.lastError { self.siteError = self.site.lastError }
                if Date().timeIntervalSince(self.lastSlow) >= self.slowSeconds { await self.refreshSlow() }
                try? await Task.sleep(nanoseconds: UInt64(self.fastSeconds * 1e9))
            }
        }
    }

    func restart() { loop?.cancel(); loop = nil; start() }

    /// Seconds between two refreshes of the live values, and of everything else.
    private var fastSeconds: Double { max(2, refreshSeconds) / Self.hurry }
    private var slowSeconds: Double { 60 / Self.hurry }
    #if DEBUG || SUNPULSE_DEV
    /// `-SunPulseHurry 50`: refresh 50 times as often, to see within minutes what days of running do.
    private static let hurry = max(1, UserDefaults.standard.double(forKey: "SunPulseHurry"))
    #else
    private static let hurry = 1.0
    #endif

    func client() -> SunPulseAPIClient {
        if token == nil { token = try? TokenFile().read() }
        return SunPulseAPIClient(baseURL: URL(string: apiAddress) ?? URL(string: "http://127.0.0.1:\(site.settings.apiPort)")!, token: token)
    }

    #if DEBUG || SUNPULSE_DEV
    @ObservationIgnored private var simulatedNextAt: Int64?
    #endif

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
            #if DEBUG || SUNPULSE_DEV
            // `-SunPulseSimulateLink probing:102` / `recovering:1`: show the probe state without an outage.
            if let spec = UserDefaults.standard.string(forKey: "SunPulseSimulateLink"), status != nil {
                let parts = spec.split(separator: ":").map(String.init)
                var link = APIStatus.Link(state: parts[0], since: Int64(Date().timeIntervalSince1970) - 600)
                if parts[0] == "probing" {
                    link.nextAt = Int64(Date().timeIntervalSince1970) + Int64(parts.count > 1 ? Int(parts[1]) ?? 102 : 102)
                    if let prev = simulatedNextAt { link.nextAt = prev } else { simulatedNextAt = link.nextAt }
                    link.interval = 180
                } else { link.rounds = parts.count > 1 ? Int(parts[1]) : 1 }
                link.cap = 180
                status?.link = link
                status?.live.lastError = "Error Domain=NSURLErrorDomain Code=-1001 \"The request timed out.\""
                connection = .gatewayOffline
            }
            #endif
        } catch let e as APIClientError {
            switch e {
            case .missingToken: connection = .noToken
            case .unauthorized: connection = .unauthorized; token = nil
            default: connection = .daemonStopped
            }
        } catch { connection = .daemonStopped }
        // Alert centre: every fast refresh (alerts are cheap and the menu bar should be current).
        // Token problems are not "service stopped": sunpulsed answers, the app just cannot read it.
        await alertCenter.refresh(client: c, reachable: connection != .daemonStopped)
        if alertCenter.alerts != alerts { alerts = alertCenter.alerts }
    }

    var alertCenter: AlertCenter { AlertCenter.shared }

    func refreshSlow() async {
        reloadSite()
        observedMaxKW = site.observedMaxKW()
        guard connection == .online || connection == .gatewayOffline else { return }
        lastSlow = Date()
        let c = client()
        let now = Date()
        let start = LocalDay.start(now)
        let yStart = LocalDay.calendar.date(byAdding: .day, value: -1, to: start)!
        // A failed request keeps what is shown (same day); only a successful answer without a row
        // for today (just after midnight) means zero so far.
        let day = dayString
        let sameDay = today?.period == day
        let zero = APIEnergy(period: day, pvKWh: 0, importedKWh: 0, exportedKWh: 0, loadKWh: 0)
        let yesterday = LocalDay.string(yStart)
        if let rows = try? await c.energy(period: "day", from: yesterday) {
            today = rows.first { $0.period == day } ?? zero
            yesterdayFrom = rows.first { $0.period == yesterday }?.dataFrom.map { Date(timeIntervalSince1970: TimeInterval($0)) }
        } else if !sameDay {
            today = zero
        }
        todayPower = (try? await c.power(from: start, to: now.addingTimeInterval(60), step: 300)) ?? (sameDay ? todayPower : [])
        if let slots = try? await c.energySlots(from: yStart, to: now.addingTimeInterval(60)) {
            todaySlots = slots.filter { $0.slot >= Int64(start.timeIntervalSince1970) }
            twoDaySlots = slots
            energyUntil = min(now, live?.date ?? now) // the gateway may be offline: compare up to the last reading
        } else {
            todaySlots = nil // older sunpulsed without slots: estimated from the power curve
        }
        if let gaps = try? await c.energyGaps(from: yStart, to: now.addingTimeInterval(60)) {
            twoDayGaps = gaps
            todayGaps = gaps.filter { $0.end > start }
        } else if !sameDay { twoDayGaps = []; todayGaps = [] }
        inverters = (try? await c.inverters()) ?? inverters
        if !sameDay || now.timeIntervalSince(lastPanelSlots) >= 600 {
            if let s = try? await c.panelSlots(from: start, to: now.addingTimeInterval(60), serials: inverters.map(\.serial)) {
                todayPanelSlots = Dictionary(grouping: s, by: \.serial)
                lastPanelSlots = now
            } else if !sameDay { todayPanelSlots = [:] }
        }
        meters = (try? await c.meters()) ?? meters
        gateway = (try? await c.gateway()) ?? gateway
        if now.timeIntervalSince(lastHealth) >= 300 {
            lastHealth = now
            gatewayHealth = (try? await c.gatewayHealth(days: 7)) ?? gatewayHealth
        }
        if now.timeIntervalSince(lastAssignment) >= 600 {
            lastAssignment = now
            if let a = try? await c.panelAssignment() { assignment = a } else { lastAssignment = .distantPast }
        }
    }

    /// Fetch the assignment suggestion now (after groups changed).
    func refreshAssignment() async {
        lastAssignment = Date()
        assignment = try? await client().panelAssignment()
    }

    /// Per-panel nameplate (W) from Settings, for "% of nameplate".
    var nameplateW: Double? { site.settings.panelNameplateW }
    /// Full scale of the panel power colours: the nameplate from Settings, else 320 W.
    nonisolated static let defaultNameplateW = 320.0
    var colorScaleW: Double { nameplateW ?? Self.defaultNameplateW }

    func refreshAll() async { await refreshFast(); lastSlow = .distantPast; await refreshSlow() }

    /// Retry: have sunpulsed poll the gateway right away, then read the result.
    func retryNow() async {
        try? await client().pollNow()
        try? await Task.sleep(nanoseconds: 2_500_000_000) // a live poll usually takes well under that
        await refreshAll()
    }

    func history(_ period: String) async -> [APIEnergy] {
        let cal = LocalDay.calendar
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
        let weekStart = LocalDay.calendar.date(byAdding: .day, value: -6, to: start)!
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

    func alertMessage(_ a: APIAlert) -> String { alertCenter.message(a) }

    static var configURL: URL { SiteStore.configURL }

    // MARK: Login item

    var launchAtLogin: Bool {
        get { SMAppService.mainApp.status == .enabled }
        set {
            do { if newValue { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } }
            catch { NSLog("SunPulse login item: \(error)") }
        }
    }
}
