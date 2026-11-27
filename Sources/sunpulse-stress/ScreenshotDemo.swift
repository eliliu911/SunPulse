// Screenshot demo (debug builds only): a made-up site — generic sun position, fake serials, a
// `.local` gateway name, a generic hip roof — behind a mock PVS6, with two weeks of simulated history, then live data.
//   swift run sunpulse-stress --screenshot 18788
// and start the Dev app with `-SunPulseScreenshotDemo YES` (it then opens the same
// "SunPulse Demo" folder and hides the demo / update banners). Nothing here is real data.
#if DEBUG
import Foundation
import Hummingbird
import SunPulseDaemon
import SunPulseKit
import SunPulseStore

/// The simulated site. Everything is a pure function of time, except the lifetime counters,
/// which integrate power minute by minute.
enum SimSite {
    /// Sun position only (no city is stored or shown); pick a place where it is around midday when
    /// you take the shots.
    static let latitude = -33.9, longitude = 151.2
    static let timeZone = TimeZone(identifier: "Australia/Sydney")!
    static let host = "pvs6.local"
    static let gatewaySerial = "DEMO000000000000"
    static let nameplateKW = 0.327

    struct Panel { var serial: String; var group: Int; var factor: Double }
    /// (name, azimuth, panel count): 14 north (southern hemisphere), 6 west, 4 east → 24 × 327 W = 7.848 kW.
    static let groups: [(name: String, orientation: String, azimuth: Double, count: Int)] =
        [("North", "N", 0, 14), ("West", "W", 270, 6), ("East", "E", 90, 4)]
    static let tilt = 18.0
    static let panels: [Panel] = {
        var out: [Panel] = []
        var n = 1
        for (g, grp) in groups.enumerated() {
            for i in 0..<grp.count {
                // Small panel-to-panel spread; one west panel a little shaded in the afternoon.
                let spread = [1.0, 0.962, 1.021, 0.984, 0.947, 1.008, 0.975, 1.03, 0.958, 0.993, 1.014, 0.969][(i * 7 + g * 3) % 12]
                let shaded = g == 1 && i == 5
                out.append(Panel(serial: String(format: "DEMO0000000000%02d", n), group: g, factor: shaded ? 0.86 : spread))
                n += 1
            }
        }
        return out
    }()

    // Weather: a 14-day pattern anchored so that "today" is clear. 1 = clear sky.
    nonisolated(unsafe) static var todayIndex = 0
    static func dayIndex(_ t: Date) -> Int {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = timeZone
        return Int((cal.startOfDay(for: t).timeIntervalSince1970 + Double(timeZone.secondsFromGMT(for: t))) / 86_400)
    }
    static func cloud(_ t: Date) -> Double {
        let pattern: [Double] = [1, 0.97, 1, 0.55, 1, 0.9, 1, 1, 0.4, 0.82, 1, 0.95, 1, 0.7]
        let d = ((todayIndex - dayIndex(t)) % 14 + 14) % 14
        let base = pattern[d]
        guard base < 0.99 else { return 1 }
        // Passing clouds on the cloudy days.
        let s = t.timeIntervalSince1970
        let wobble = 0.5 + 0.5 * sin(s / 1_700) * sin(s / 4_100 + Double(d))
        return max(0.08, min(1, base * (0.65 + 0.5 * wobble)))
    }

    static func panelKW(_ p: Panel, at t: Date) -> Double {
        let sun = ArrayModel.sun(at: t, latitude: latitude, longitude: longitude)
        guard sun.elevation > 0 else { return 0 }
        let poa = ArrayModel.clearSkyPOA(elevation: sun.elevation, azimuth: sun.azimuth, tilt: tilt,
                                         planeAzimuth: groups[p.group].azimuth)
        var f = p.factor
        if p.factor < 0.9 && !(200...320).contains(sun.azimuth) { f = 1 } // shade only in the afternoon (sun in the west)
        return min(0.32, nameplateKW * 0.88 * poa / 1000 * cloud(t) * f)
    }
    static func pvKW(at t: Date) -> Double { panels.reduce(0) { $0 + panelKW($1, at: t) } }

    static func loadKW(at t: Date) -> Double {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = timeZone
        let c = cal.dateComponents([.hour, .minute, .second], from: t)
        let h = Double(c.hour ?? 0) + Double(c.minute ?? 0) / 60 + Double(c.second ?? 0) / 3600
        func bump(_ at: Double, _ w: Double, _ kw: Double) -> Double { kw * exp(-pow((h - at) / w, 2)) }
        let s = t.timeIntervalSince1970
        let appliances = 0.9 * max(0, sin(s / 533) * sin(s / 1_290)) + 0.35 * max(0, sin(s / 211))
        let fridge = (Int(s / 900) % 3 == 0) ? 0.12 : 0
        return 0.36 + fridge + bump(7.2, 0.8, 1.0) + bump(12.8, 2.2, 0.45) + bump(18.9, 1.7, 1.8) + appliances
    }

    // Lifetime counters (kWh), integrated each simulated minute.
    nonisolated(unsafe) static var integratedTo: Date?
    nonisolated(unsafe) static var pvEn = 18_420.0, impEn = 9_861.0, expEn = 12_133.0, loadEn = 16_148.0
    nonisolated(unsafe) static var panelEn: [Double] = panels.map { 18_420.0 / 24 * $0.factor }
    static let lock = NSLock()

    static func advance(to t: Date) {
        lock.lock(); defer { lock.unlock() }
        guard var from = integratedTo else { integratedTo = t; return }
        while from < t {
            let step = min(60, t.timeIntervalSince(from))
            let mid = from.addingTimeInterval(step / 2)
            let pv = pvKW(at: mid), load = loadKW(at: mid), net = load - pv
            pvEn += pv * step / 3600; loadEn += load * step / 3600
            if net > 0 { impEn += net * step / 3600 } else { expEn += -net * step / 3600 }
            for (i, p) in panels.enumerated() { panelEn[i] += panelKW(p, at: mid) * step / 3600 }
            from = from.addingTimeInterval(step)
        }
        integratedTo = t
    }
}

/// Wall clock for the collector: simulated during the backfill, real afterwards.
final class SimClock: @unchecked Sendable {
    private let lock = NSLock()
    private var fixed: Date?
    var now: Date { lock.lock(); defer { lock.unlock() }; return fixed ?? Date() }
    func set(_ d: Date?) { lock.lock(); fixed = d; lock.unlock() }
}

final class ScreenshotPVS: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var clock = SimClock()
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let url = request.url!
        let text = url.path == "/auth" ? #"{"session":"mock-session"}"# : Self.body(query: url.query ?? "", t: Self.clock.now)
        let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                                   headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(text.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    static func json(_ d: [String: Any]) -> String {
        String(data: try! JSONSerialization.data(withJSONObject: d, options: [.sortedKeys]), encoding: .utf8)!
    }
    static func r(_ v: Double, _ n: Int = 3) -> String { String(format: "%.\(n)f", v) }

    static func body(query: String, t: Date) -> String {
        SimSite.advance(to: t)
        let ts = Int(t.timeIntervalSince1970)
        let iso = ISO8601DateFormatter().string(from: t)
        let pv = SimSite.pvKW(at: t), load = SimSite.loadKW(at: t), net = load - pv
        if query.contains("sp_live") || query.contains("livedata") {
            return json(["/sys/livedata/time": "\(ts)", "/sys/livedata/pv_p": r(pv), "/sys/livedata/pv_en": r(SimSite.pvEn),
                         "/sys/livedata/net_p": r(net), "/sys/livedata/net_en": r(SimSite.impEn - SimSite.expEn),
                         "/sys/livedata/site_load_p": r(load), "/sys/livedata/site_load_en": r(SimSite.loadEn),
                         "/sys/livedata/ess_p": "nan", "/sys/livedata/soc": "nan"])
        }
        if query.contains("sp_inv") || query.contains("inverter") {
            var d: [String: Any] = [:]
            for (i, p) in SimSite.panels.enumerated() {
                let kw = SimSite.panelKW(p, at: t)
                guard kw > 0.001 || SunPosition.elevation(at: t, latitude: SimSite.latitude, longitude: SimSite.longitude) > -3 else { continue }
                let k = "/sys/devices/inverter/\(i)/"
                let vdc = kw > 0 ? 54.5 + 3 * kw / 0.32 : 0
                d[k + "sn"] = p.serial; d[k + "prodMdlNm"] = "AC_Module_Type_E"; d[k + "msmtEps"] = iso
                d[k + "p3phsumKw"] = r(kw, 4); d[k + "vln3phavgV"] = r(241.2 + Double(i % 5) * 0.3, 2)
                d[k + "i3phsumA"] = r(kw / 0.241, 2); d[k + "freqHz"] = "60.0"
                d[k + "tHtsnkDegc"] = "\(Int(14 + 32 * kw / 0.32))"; d[k + "ltea3phsumKwh"] = r(SimSite.panelEn[i], 4)
                d[k + "vMppt1V"] = r(vdc, 2); d[k + "iMppt1A"] = r(kw > 0 ? kw * 1.04 / vdc * 1000 : 0, 2)
                d[k + "pMppt1Kw"] = r(kw * 1.04, 4)
            }
            return json(d)
        }
        if query.contains("sp_mtr") || query.contains("meter") {
            let pf = 0.97 + 0.02 * sin(t.timeIntervalSince1970 / 900)
            func meter(_ i: Int, sn: String, kw: Double, ct: Int, imp: Double, exp: Double, netEn: Double) -> [String: Any] {
                let k = "/sys/devices/meter/\(i)/", amps = abs(kw) * 1000 / 240
                return [k + "sn": sn, k + "prodMdlNm": sn.hasSuffix("p") ? "PVS6M0400p" : "PVS6M0400c", k + "msmtEps": iso,
                        k + "p3phsumKw": r(kw), k + "p1Kw": r(kw * 0.52), k + "p2Kw": r(kw * 0.48),
                        k + "q3phsumKvar": r(abs(kw) * 0.18), k + "s3phsumKva": r(abs(kw) / pf), k + "totPfRto": r(pf, 3),
                        k + "v1nV": "121.4", k + "v2nV": "120.9", k + "v12V": "242.3", k + "i1A": r(amps * 1.04, 2),
                        k + "i2A": r(amps * 0.96, 2), k + "freqHz": "60.01", k + "posLtea3phsumKwh": r(imp),
                        k + "negLtea3phsumKwh": r(exp), k + "netLtea3phsumKwh": r(netEn), k + "ctSclFctr": "\(ct)"]
            }
            let prod = meter(0, sn: "PVS6M00000000p", kw: pv, ct: 50, imp: SimSite.pvEn, exp: 0.2, netEn: SimSite.pvEn)
            let cons = meter(1, sn: "PVS6M00000000c", kw: net, ct: 100, imp: SimSite.impEn, exp: SimSite.expEn,
                             netEn: SimSite.impEn - SimSite.expEn)
            return json(prod.merging(cons) { a, _ in a })
        }
        if query.contains("sp_info") || query.contains("info") {
            let up = 3_456_000 + t.timeIntervalSince1970.truncatingRemainder(dividingBy: 86_400)
            return json(["/sys/info/model": "PVS6", "/sys/info/serialnum": SimSite.gatewaySerial,
                         "/sys/info/sw_rev": "2025.09, Build 61840", "/sys/info/hwrev": "6.02",
                         "/sys/info/uptime": r(up, 0), "/sys/info/cpu_usage": "\(8 + ts % 5)",
                         "/sys/info/ram_usage": "41", "/sys/info/flash_usage": "27"])
        }
        return json(["/sys/pvs/flashwear_type_b": "0x01"])
    }
}

/// A generic hip roof (16 × 10 m, ridge east–west) with the demo's three arrays, written as the
/// roof seeds the app imports on first launch. Nothing here is a real house.
func writeDemoRoof(to folder: URL) throws {
    let s = 20.0, o = 200.0
    func P(_ x: Double, _ y: Double) -> [Double] { [o + x * s, o - y * s] }
    let north = [3.55, 1.85].flatMap { y in stride(from: -3.45, through: 3.46, by: 1.15).map { P($0, y) } }
    let west = [-6.15, -4.75].flatMap { x in [-1.1, 0, 1.1].map { P(x, $0) } }
    let east = [4.85, 6.2].flatMap { x in [-0.55, 0.55].map { P(x, $0) } }
    let layout: [String: Any] = [
        "version": 1, "origin": [o, o], "pixelsPerMeter": s,
        "outline": [P(-8, 5), P(8, 5), P(8, -5), P(-8, -5)],
        "ridges": [["from": P(-4, 0), "to": P(4, 0)]],
        "eaveHeight": 3.0, "ridgeHeight": 5.2, "panelBaseHeight": 3.3, "panelLength": 1.56, "panelWidth": 1.05,
        "tilt": SimSite.tilt,
        "arrays": [["group": "North", "azimuth": 0, "slots": north],
                   ["group": "West", "azimuth": 270, "slots": west],
                   ["group": "East", "azimuth": 90, "slots": east]],
        // Generic wall equipment on the west wall (for the device cards; made-up ratings).
        "equipment": [
            ["kind": "mainPanel", "at": P(-8, -3.0), "dx": -0.14, "zLow": 0.6, "zHigh": 1.9, "halfWidth": 0.32, "halfDepth": 0.12,
             "wall": "west", "note": ["zh-Hans": ["200 A"], "en": ["200 A"]]],
            ["kind": "acDisconnect", "at": P(-8, -2.0), "dx": -0.14, "zLow": 1.0, "zHigh": 1.55, "halfWidth": 0.18, "halfDepth": 0.1,
             "wall": "west", "note": ["zh-Hans": ["60 A"], "en": ["60 A"]], "conduitFromRoof": true],
            ["kind": "subPanel", "at": P(-8, -1.2), "dx": -0.14, "zLow": 1.0, "zHigh": 1.9, "halfWidth": 0.28, "halfDepth": 0.1,
             "wall": "west", "note": ["zh-Hans": ["40 A"], "en": ["40 A"]]],
            ["kind": "pvs6", "at": P(-8, -0.4), "dx": -0.14, "zLow": 1.15, "zHigh": 1.8, "halfWidth": 0.22, "halfDepth": 0.1, "wall": "west"],
        ],
    ]
    try JSONSerialization.data(withJSONObject: layout, options: [.prettyPrinted, .sortedKeys])
        .write(to: folder.appendingPathComponent("roof-layout.json"))
    var next = [0, 0, 0]
    let p: [[Double]] = [[0, 0, 0, 1], [0, 1, 0, 0], [0, 0, 1, 0]] // [south, west, east, north]
    let entries: [[String: Any]] = SimSite.panels.map { panel in
        defer { next[panel.group] += 1 }
        return ["serial": panel.serial, "p": p[panel.group], "array": SimSite.groups[panel.group].name, "slot": next[panel.group]]
    }
    try JSONSerialization.data(withJSONObject: ["source": "screenshot-demo", "panels": entries], options: [.prettyPrinted, .sortedKeys])
        .write(to: folder.appendingPathComponent("panel-orientation.json"))
}

/// Creates the demo database (fresh), seeds the site, backfills `days` days and serves the API.
func runScreenshotDemo(port: Int, days: Int = 14) async throws {
    setvbuf(stdout, nil, _IOLBF, 0) // progress lines show up when piped
    let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("SunPulse Demo")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let path = folder.appendingPathComponent("sunpulse.sqlite").path
    for ext in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: path + ext) }
    let db = try SunPulseDatabase(path: path, timeZone: SimSite.timeZone)
    typealias K = SiteSettings.Key
    try db.setSettings([
        K.host: SimSite.host, K.passwordSet: "1", K.tokenSet: "1", K.apiPort: String(port),
        K.ratedKW: "7.848", K.latitude: String(SimSite.latitude), K.longitude: String(SimSite.longitude),
        K.timeZone: SimSite.timeZone.identifier, K.locationSource: "manual",
        K.panelNameplateW: "327", K.panelModel: "SPR-E20-327-E-AC",
        K.importedConfig: "1", K.importedApp: "1", K.importedSeed: "screenshot-demo",
    ])
    try writeDemoRoof(to: folder)
    var groupIDs: [Int64] = []
    for g in SimSite.groups {
        groupIDs.append(try db.addPanelGroup(name: g.name, orientation: g.orientation, azimuth: g.azimuth,
                                             tilt: SimSite.tilt, expectedCount: g.count).id)
    }
    let config = DaemonConfig.effective(bootstrap: nil, settings: SiteSettings(try db.settings()), observedMaxKW: nil)

    let clock = ScreenshotPVS.clock
    let client = PVSClient(configuration: PVSConfiguration(baseURL: URL(string: "https://pvs.mock.invalid")!, password: "mock"),
                           protocolClasses: [ScreenshotPVS.self])
    let collector = Collector(source: client, db: db, config: config, clock: { clock.now })

    // Backfill: live every minute, devices every 5 min, gateway every 15 min, housekeeping hourly.
    let now = Date()
    SimSite.todayIndex = SimSite.dayIndex(now)
    var cal = Calendar(identifier: .gregorian); cal.timeZone = SimSite.timeZone
    var t = cal.date(byAdding: .day, value: -(days - 1), to: cal.startOfDay(for: now))!
    var step = 0, assigned = false
    print("screenshot demo: backfilling \(days) days into \(path)")
    while t < now {
        clock.set(t)
        _ = await collector.tick(.live)
        if step % 5 == 0 {
            _ = await collector.tick(.devices)
            // Panels are listed (and get a device row) only in daylight: assign once they all exist.
            if !assigned, SimSite.pvKW(at: t) > 1 {
                for (g, id) in groupIDs.enumerated() {
                    try db.assignPanels(SimSite.panels.filter { $0.group == g }.map(\.serial), to: id)
                }
                assigned = true
            }
        }
        if step % 15 == 0 { _ = await collector.tick(.gateway) }
        if step % 60 == 0 { await collector.maintain() }
        step += 1
        if step % 1440 == 0 { print("  day \(step / 1440) of \(days)") }
        t = t.addingTimeInterval(60)
    }
    clock.set(nil)
    await collector.markDemo()
    let token = (try? TokenFile().read()) ?? "demo"
    let app = Application(router: SunPulseAPI.router(db: db, collector: collector, token: token),
                          configuration: .init(address: .hostname("127.0.0.1", port: port)))
    print("screenshot demo API on http://127.0.0.1:\(port)/api/v1 (\(step) simulated minutes)")
    let collecting = Task { await collector.run() }
    try await app.runService()
    collecting.cancel()
}
#endif
