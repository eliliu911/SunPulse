// Stress harness: drives the real Collector + PVSClient against a mocked PVS6 (URLProtocol, no
// network) with timeouts, expired sessions (401 → re-login) and 500s, and reports RSS growth and
// the maximum number of concurrent requests. Usage:
//   swift run -c release sunpulse-stress [rounds=5000] [intervalMs=100] [dbPath]
//   swift run sunpulse-stress --serve 18788   (demo API with daytime-like mock data, no faults;
//                                              point the app at it: -apiAddress http://127.0.0.1:18788)
//   swift run sunpulse-stress --screenshot 18788   (made-up site for README screenshots; see ScreenshotDemo.swift)
import Darwin
import Foundation
import GRDB
import Hummingbird
import SunPulseDaemon
import SunPulseKit
import SunPulseStore

// MARK: Mock gateway

final class MockPVS: URLProtocol, @unchecked Sendable {
    struct Stats { var requests = 0, logins = 0, timeouts = 0, expired = 0, errors = 0, active = 0, maxActive = 0 }
    nonisolated(unsafe) static var stats = Stats()
    nonisolated(unsafe) static var rng = SplitMix(seed: 42)
    nonisolated(unsafe) static var sessionValid = false
    nonisolated(unsafe) static var tick = 0
    /// Demo mode: no injected faults, device timestamps follow the real clock.
    nonisolated(unsafe) static var demo = false
    static let lock = NSLock()

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let url = request.url!
        let query = url.query ?? ""
        let cookie = request.value(forHTTPHeaderField: "Cookie")
        Self.lock.lock()
        Self.stats.requests += 1
        Self.stats.active += 1
        Self.stats.maxActive = max(Self.stats.maxActive, Self.stats.active)
        let roll = Self.rng.next() % 1000
        enum Outcome { case timeout, status(Int, String), ok(String) }
        let outcome: Outcome
        if url.path == "/auth" {
            Self.stats.logins += 1
            Self.sessionValid = true
            outcome = .ok(#"{"session":"mock-session"}"#)
        } else if Self.demo {
            outcome = Self.sessionValid ? .ok(Self.body(query: query, tick: Self.tick)) : .status(401, "login first")
        } else if roll < 30 {
            Self.stats.timeouts += 1; outcome = .timeout
        } else if roll < 60 || !Self.sessionValid || cookie == nil {
            Self.stats.expired += 1; Self.sessionValid = false; outcome = .status(401, "session expired")
        } else if roll < 80 {
            Self.stats.errors += 1; outcome = .status(500, "internal error")
        } else {
            outcome = .ok(Self.body(query: query, tick: Self.tick))
        }
        Self.lock.unlock()

        // Answer asynchronously, like a real network round trip.
        let delay: Double = { if case .timeout = outcome { return 0.02 } else { return 0.002 } }()
        DispatchQueue.global().asyncAfter(deadline: .now() + delay) { [self] in
            Self.lock.lock(); Self.stats.active -= 1; Self.lock.unlock()
            switch outcome {
            case .timeout:
                client?.urlProtocol(self, didFailWithError: URLError(.timedOut))
            case .status(let code, let text):
                respond(code, text)
            case .ok(let text):
                respond(200, text)
            }
        }
    }

    private func respond(_ code: Int, _ text: String) {
        let resp = HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: "HTTP/1.1",
                                   headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(text.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    static func body(query: String, tick: Int) -> String {
        let t = Self.demo ? Int(Date().timeIntervalSince1970) : 1_750_000_000 + tick * 10
        if query.contains("sp_live") || query.contains("livedata") {
            let pv = 3.0 + Double(tick % 50) / 25
            return """
            {"/sys/livedata/time":"\(t)","/sys/livedata/pv_p":"\(pv)","/sys/livedata/pv_en":"\(40000 + Double(tick) * 0.01)",
             "/sys/livedata/net_p":"\(1.8 - pv)","/sys/livedata/net_en":"\(6000 - Double(tick) * 0.003)",
             "/sys/livedata/site_load_p":"1.8","/sys/livedata/site_load_en":"\(46000 + Double(tick) * 0.005)"}
            """
        }
        if query.contains("sp_inv") || query.contains("inverter") {
            let iso = ISO8601DateFormatter().string(from: Date(timeIntervalSince1970: TimeInterval(t)))
            let items = (0..<20).map { i in
                """
                "/sys/devices/inverter/\(i)/sn":"E0010000000\(String(format: "%04d", i))",
                "/sys/devices/inverter/\(i)/p3phsumKw":"\(0.2 + Double(i % 5) * 0.01)",
                "/sys/devices/inverter/\(i)/ltea3phsumKwh":"\(1000 + Double(tick) * 0.001 + Double(i))",
                "/sys/devices/inverter/\(i)/msmtEps":"\(iso)"
                """
            }
            return "{" + items.joined(separator: ",") + "}"
        }
        if query.contains("sp_mtr") || query.contains("meter") {
            return #"{"/sys/devices/meter/0/sn":"PVS6M0000p","/sys/devices/meter/0/p3phsumKw":"3.1","/sys/devices/meter/0/netLtea3phsumKwh":"40000"}"#
        }
        if query.contains("sp_info") || query.contains("info") {
            return #"{"/sys/info/sw_rev":"2025.06","/sys/info/uptime":"\#(tick)"}"#
        }
        return #"{"/sys/pvs/flashwear_type_b":"10"}"#
    }
}

struct SplitMix { var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}

func residentMB() -> Double {
    var info = mach_task_basic_info()
    var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / MemoryLayout<natural_t>.size)
    let kr = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
            task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
        }
    }
    return kr == KERN_SUCCESS ? Double(info.resident_size) / 1_048_576 : -1
}

/// Bytes in use across malloc zones (live heap), to tell real growth from page cache / allocator slack.
func heapMB() -> Double { Double(mstats().bytes_used) / 1_048_576 }

func fileMB(_ path: String) -> Double {
    ["", "-wal"].compactMap { (try? FileManager.default.attributesOfItem(atPath: path + $0)[.size]) as? NSNumber }
        .reduce(0) { $0 + $1.doubleValue } / 1_048_576
}

final class FakeClock: @unchecked Sendable {
    private let lock = NSLock()
    private var t = Date(timeIntervalSince1970: 1_750_000_000)
    var now: Date { lock.lock(); defer { lock.unlock() }; return t }
    func advance(_ s: TimeInterval) { lock.lock(); t += s; lock.unlock() }
}

// MARK: Run

let args = CommandLine.arguments
#if DEBUG
// Demo server: debug builds only, so a release binary can never serve mock data.
if args.count > 2, args[1] == "--screenshot", let port = Int(args[2]) {
    try await runScreenshotDemo(port: port)
    exit(0)
}
// `--copy <port>`: serves a read-only snapshot of the real database (copied with SQLite's backup
// into the "SunPulse Demo" folder, which Dev builds open with -SunPulseScreenshotDemo YES) and
// never polls anything: for testing history views against real data.
if args.count > 2, args[1] == "--copy", let port = Int(args[2]) {
    let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    let folder = support.appendingPathComponent("SunPulse Demo")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    // The demo's seed files would otherwise be imported over the copied roof.
    for f in ["roof-layout.json", "panel-orientation.json", "panel-corrections.json"] {
        try? FileManager.default.removeItem(at: folder.appendingPathComponent(f))
    }
    let path = folder.appendingPathComponent("sunpulse.sqlite").path
    for ext in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: path + ext) }
    var ro = Configuration(); ro.readonly = true
    let source = try DatabaseQueue(path: support.appendingPathComponent("SunPulse/sunpulse.sqlite").path, configuration: ro)
    let copy = try DatabaseQueue(path: path)
    try source.backup(to: copy)
    try source.close(); try copy.close()
    let db = try SunPulseDatabase(path: path)
    let client = PVSClient(configuration: PVSConfiguration(baseURL: URL(string: "https://pvs.mock.invalid")!, password: "mock"),
                           protocolClasses: [MockPVS.self])
    let collector = Collector(source: client, db: db, config: DaemonConfig(host: "https://pvs.mock.invalid"))
    await collector.markDemo() // never run: nothing is polled
    let token = (try? TokenFile().read()) ?? "demo"
    let app = Application(router: SunPulseAPI.router(db: db, collector: collector, token: token),
                          configuration: .init(address: .hostname("127.0.0.1", port: port)))
    print("copy API on http://127.0.0.1:\(port)/api/v1 (snapshot, no polling)")
    try await app.runService()
    exit(0)
}
if args.count > 2, args[1] == "--serve", let port = Int(args[2]) {
    MockPVS.demo = true
    let path = NSTemporaryDirectory() + "sunpulse-demo-\(getpid()).sqlite"
    let db = try SunPulseDatabase(path: path)
    let client = PVSClient(configuration: PVSConfiguration(baseURL: URL(string: "https://pvs.mock.invalid")!,
                                                           password: "mock"),
                           protocolClasses: [MockPVS.self])
    let collector = Collector(source: client, db: db, config: DaemonConfig(host: "https://pvs.mock.invalid"))
    await collector.markDemo()
    let token = (try? TokenFile().read()) ?? "demo"
    let app = Application(router: SunPulseAPI.router(db: db, collector: collector, token: token),
                          configuration: .init(address: .hostname("127.0.0.1", port: port)))
    print("demo API on http://127.0.0.1:\(port)/api/v1 (mock PVS6, db \(path))")
    let ticker = Task { while !Task.isCancelled { MockPVS.lock.withLock { MockPVS.tick += 1 }; try? await Task.sleep(nanoseconds: 10_000_000_000) } }
    let collecting = Task { await collector.run() }
    try await app.runService()
    collecting.cancel(); ticker.cancel()
    exit(0)
}
#endif
let rounds = args.count > 1 ? Int(args[1]) ?? 5000 : 5000
let intervalMs = args.count > 2 ? Int(args[2]) ?? 100 : 100
let dbPath = args.count > 3 ? args[3] : NSTemporaryDirectory() + "sunpulse-stress-\(getpid()).sqlite"
try? FileManager.default.removeItem(atPath: dbPath)

let client = PVSClient(configuration: PVSConfiguration(baseURL: URL(string: "https://pvs.mock.invalid")!,
                                                       password: "mock", timeout: 1),
                       protocolClasses: [MockPVS.self])
let db = try SunPulseDatabase(path: dbPath, timeZone: TimeZone(identifier: "UTC")!)
let clock = FakeClock()
let collector = Collector(source: client, db: db, config: DaemonConfig(host: "https://pvs.mock.invalid"),
                          clock: { clock.now })

print("sunpulse-stress rounds=\(rounds) interval=\(intervalMs)ms db=\(dbPath)")
let rssStart = residentMB()
var samples: [(Int, Double)] = [(0, rssStart)]
print(String(format: "round %5d  rss %.1f MB", 0, rssStart))
let started = Date()

for round in 1...rounds {
    MockPVS.lock.withLock { MockPVS.tick = round }
    clock.advance(10)
    // The three poll kinds race each other, as in Collector.run(); PVSClient must serialise them.
    await withTaskGroup(of: Void.self) { g in
        g.addTask { _ = await collector.tick(.live) }
        if round % 6 == 0 { g.addTask { _ = await collector.tick(.devices) } }
        if round % 30 == 0 { g.addTask { _ = await collector.tick(.gateway) } }
    }
    if round % 360 == 0 { await collector.maintain() } // one simulated hour
    try? await Task.sleep(nanoseconds: UInt64(intervalMs) * 1_000_000)
    if round % 500 == 0 {
        let r = residentMB()
        samples.append((round, r))
        print(String(format: "round %5d  rss %.1f MB  heap %.2f MB  db %.1f MB  inFlightMax(client)=%d",
                     round, r, heapMB(), fileMB(dbPath), await client.maxInFlight))
    }
}

let s = MockPVS.stats
let maxClient = await client.maxInFlight
let rssEnd = residentMB()
let status = await collector.currentStatus()
print("""
---
elapsed          \(String(format: "%.0f", Date().timeIntervalSince(started))) s
requests         \(s.requests)  logins \(s.logins)  timeouts \(s.timeouts)  401 \(s.expired)  500 \(s.errors)
max in flight    mock=\(s.maxActive) client=\(maxClient)
live failures    \(status.live.consecutiveFailures) now, last error: \(status.live.lastError ?? "-")
rss              start \(String(format: "%.1f", rssStart)) MB → end \(String(format: "%.1f", rssEnd)) MB \
(after warm-up r500: \(String(format: "%.1f", samples.count > 1 ? samples[1].1 : rssStart)) MB)
""")
try? FileManager.default.removeItem(atPath: dbPath)
for ext in ["-wal", "-shm"] { try? FileManager.default.removeItem(atPath: dbPath + ext) }
exit(s.maxActive <= 1 && maxClient <= 1 ? 0 : 2)
