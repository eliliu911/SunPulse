import XCTest
@testable import SunPulseKit

/// Offline stub for the varserver: answers by path/query, records requests. No network.
final class StubProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var handler: ((URLRequest) -> (Int, [String: String], Data))?
    nonisolated(unsafe) static var requests: [URLRequest] = []
    private static let lock = NSLock()

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.lock.withLock { Self.requests.append(request) }
        let (status, headers, body) = Self.handler?(request) ?? (500, [:], Data())
        let resp = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
        client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

final class Counter: @unchecked Sendable { var logins = 0 }
final class Box: @unchecked Sendable {
    private let lock = NSLock()
    private var _items: [String] = []
    func append(_ s: String) { lock.withLock { _items.append(s) } }
    var items: [String] { lock.withLock { _items } }
}

final class PVSClientTests: XCTestCase {
    private func makeClient() -> PVSClient {
        StubProtocol.requests = []
        return PVSClient(configuration: PVSConfiguration(baseURL: URL(string: "https://pvs.test")!, password: "x"),
                         protocolClasses: [StubProtocol.self])
    }

    override func tearDown() { StubProtocol.handler = nil }

    /// 0.11.4: requests from all loops go out one at a time (never two in flight), every request
    /// asks for gzip only (no br), and one session serves them all (a single login).
    func testRequestsAreSerialGzipOnlyOneSession() async throws {
        StubProtocol.handler = { req in
            Thread.sleep(forTimeInterval: 0.02) // a slow gateway: calls would overlap if not queued
            if req.url?.query == "login" { return (200, [:], Data(#"{"session":"s1"}"#.utf8)) }
            return (200, [:], Data(#"{"/sys/livedata/pv_p": 1.5}"#.utf8))
        }
        let client = makeClient()
        try await withThrowingTaskGroup(of: Void.self) { g in
            for i in 0..<8 {
                g.addTask {
                    if i % 2 == 0 { _ = try await client.vars(match: PVSClient.matchLivedata) }
                    else { _ = try await client.vars(names: ["/sys/info/sw_rev"]) }
                }
            }
            try await g.waitForAll()
        }
        let maxInFlight = await client.maxInFlight
        let count = await client.requestCount
        XCTAssertEqual(maxInFlight, 1)
        XCTAssertEqual(count, 9) // one login + 8 queries
        let reqs = StubProtocol.requests
        XCTAssertEqual(reqs.filter { $0.url?.query == "login" }.count, 1)
        XCTAssertEqual(Set(reqs.map { $0.value(forHTTPHeaderField: "Accept-Encoding") }), ["gzip"])
        XCTAssertTrue(reqs.dropFirst().allSatisfy { $0.value(forHTTPHeaderField: "Cookie") == "session=s1" })
    }

    func testMatchWith400IsEmptyAndCookieIsSent() async throws {
        StubProtocol.handler = { req in
            let q = req.url?.query ?? ""
            if q == "login" { return (200, ["Set-Cookie": "session=abc123; Path=/"], Data("{}".utf8)) }
            if q.contains("inverter") { return (400, [:], Data("no match".utf8)) }
            return (200, [:], Data(#"{"/sys/livedata/pv_p": 1.5}"#.utf8))
        }
        let client = makeClient()
        let inv = try await client.vars(match: PVSClient.matchInverters)
        XCTAssertTrue(inv.isEmpty)
        let live = try await client.vars(match: PVSClient.matchLivedata)
        XCTAssertEqual(live["/sys/livedata/pv_p"] as? Double, 1.5)

        // A match that stays 400 right after a fresh login is "nothing there" and is not retried
        // (no further logins) during the quiet period.
        let again = try await client.vars(match: PVSClient.matchInverters)
        XCTAssertTrue(again.isEmpty)

        let reqs = StubProtocol.requests
        XCTAssertEqual(reqs.filter { $0.url?.query == "login" }.count, 2, "one re-login for the first 400 only")
        XCTAssertTrue(reqs[0].value(forHTTPHeaderField: "Authorization")?.hasPrefix("Basic ") == true)
        for r in reqs where r.url?.query != "login" { XCTAssertEqual(r.value(forHTTPHeaderField: "Cookie"), "session=abc123") }
    }

    /// 0.11.15: at night the inverter match and its blob fallback both stay 400. Only the first
    /// one logs in again; the fallback, right after that futile re-login on the same session, is
    /// taken as empty. Both stay quiet for the period the collector set (an hour at night).
    func testInverterFallbackDoesNotLogInTwiceAtNight() async throws {
        let state = Counter()
        StubProtocol.handler = { req in
            let q = req.url?.query ?? ""
            if q == "login" { state.logins += 1; return (200, [:], Data(#"{"session":"s\#(state.logins)"}"#.utf8)) }
            if q.contains("inverter") { return (400, [:], Self.bad0040) }
            return (200, [:], Data(#"{"/sys/devices/meter/0/sn":"M1c"}"#.utf8))
        }
        let client = makeClient()
        await client.setQuietPeriod(PVSClient.nightQuietPeriod)
        _ = try await client.vars(match: PVSClient.matchMeters, cache: "sp_mtr") // first login, session s1
        let inv = try await client.inverters()
        XCTAssertTrue(inv.isEmpty)
        XCTAssertEqual(state.logins, 2, "one re-login for the inverter match, none for its fallback")
        let relogins = await client.relogins
        XCTAssertEqual(relogins, 1)
        // Next device poll within the hour: no login, no retry; meters still answer.
        let before = StubProtocol.requests.count
        _ = try await client.inverters()
        let meters = try await client.vars(match: PVSClient.matchMeters, cache: "sp_mtr")
        XCTAssertEqual(meters["/sys/devices/meter/0/sn"] as? String, "M1c")
        XCTAssertEqual(state.logins, 2)
        XCTAssertEqual(StubProtocol.requests.count - before, 3, "two quiet inverter queries + one meter query")
    }

    static let bad0040 = Data(#"{"status": 400, "description" : "Bad request", "errorcode" : "0x0040"}"#.utf8)

    /// The gateway dropped the cache / session: 400 0x0040, then fine after one re-login under a new cache name.
    func testBadRequest0040ReloginsOnceWithNewCacheName() async throws {
        let state = Counter()
        StubProtocol.handler = { req in
            let q = req.url?.query ?? ""
            if q == "login" { state.logins += 1; return (200, [:], Data(#"{"session":"s\#(state.logins)"}"#.utf8)) }
            // Session 1 works for the first (cache-creating) call only; later the cache is gone.
            if req.value(forHTTPHeaderField: "Cookie") == "session=s1" && !q.contains("match=") {
                return (400, [:], Self.bad0040)
            }
            return (200, [:], Data(#"{"/sys/livedata/pv_p":"1.0"}"#.utf8))
        }
        let client = makeClient()
        var seen: [String] = []
        let log = Box()
        await client.setReloginHandler { log.append($0) }
        _ = try await client.vars(match: PVSClient.matchLivedata, cache: "sp_live") // creates the cache
        let live = try await client.vars(match: PVSClient.matchLivedata, cache: "sp_live") // 400 → re-login → ok
        XCTAssertEqual(live["/sys/livedata/pv_p"] as? String, "1.0")
        XCTAssertEqual(state.logins, 2, "exactly one re-login")
        let relogins = await client.relogins
        XCTAssertEqual(relogins, 1)
        XCTAssertTrue(log.items.first?.contains("0x0040") == true, "\(log.items)")
        seen = StubProtocol.requests.compactMap { $0.url?.query }
        let retry = try XCTUnwrap(seen.last)
        XCTAssertTrue(retry.contains("match="), "the cache is rebuilt with match: \(retry)")
        XCTAssertTrue(retry.contains("cache=sp_live_"), "under a new name: \(retry)")
    }

    /// Always 400: one re-login and one retry, then an error (the collector backs off).
    func testPersistent400RetriesOnceThenThrows() async {
        let state = Counter()
        StubProtocol.handler = { req in
            if req.url?.query == "login" { state.logins += 1; return (200, [:], Data(#"{"session":"s"}"#.utf8)) }
            return (400, [:], Self.bad0040)
        }
        let client = makeClient()
        do {
            _ = try await client.vars(names: ["/sys/pvs/flashwear_type_b"])
            XCTFail("expected error")
        } catch {
            XCTAssertEqual((error as? PVSError).map { if case .http(400, _) = $0 { true } else { false } }, true)
        }
        XCTAssertEqual(state.logins, 2)
        XCTAssertEqual(StubProtocol.requests.filter { $0.url?.query != "login" }.count, 2, "original + one retry")
        // Within the quiet period the same failing query neither logs in nor retries again.
        _ = try? await client.vars(names: ["/sys/pvs/flashwear_type_b"])
        XCTAssertEqual(state.logins, 2)
        XCTAssertEqual(StubProtocol.requests.filter { $0.url?.query != "login" }.count, 3)
    }

    /// A cached match that still fails after the rebuild falls back to a plain match next time.
    func testCachedMatchFallsBackToPlainMatch() async throws {
        StubProtocol.handler = { req in
            let q = req.url?.query ?? ""
            if q == "login" { return (200, [:], Data(#"{"session":"s"}"#.utf8)) }
            return q.contains("cache=") ? (400, [:], Self.bad0040) : (200, [:], Data(#"{"/sys/info/model":"PVS6"}"#.utf8))
        }
        let client = makeClient()
        let first = try await client.vars(match: PVSClient.matchInfo, cache: "sp_info")
        XCTAssertTrue(first.isEmpty)
        let second = try await client.vars(match: PVSClient.matchInfo, cache: "sp_info")
        XCTAssertEqual(second["/sys/info/model"] as? String, "PVS6")
        XCTAssertFalse(StubProtocol.requests.last?.url?.query?.contains("cache=") ?? true)
    }

    func testUnauthorizedReloginsOnceThenThrowsWithBody() async {
        StubProtocol.handler = { req in
            if req.url?.query == "login" { return (200, ["Set-Cookie": "session=s"], Data()) }
            return (401, [:], Data("expired".utf8))
        }
        let client = makeClient()
        do {
            _ = try await client.vars(match: PVSClient.matchLivedata)
            XCTFail("expected error")
        } catch {
            XCTAssertEqual(error as? PVSError, .http(status: 401, body: "expired"))
        }
        XCTAssertEqual(StubProtocol.requests.filter { $0.url?.query == "login" }.count, 2)
    }

    func testSessionFromLoginBodyIsSentAsCookie() async throws {
        StubProtocol.handler = { req in
            if req.url?.query == "login" { return (200, [:], Data(#"{"session":"tok42"}"#.utf8)) }
            let ok = req.value(forHTTPHeaderField: "Cookie") == "session=tok42"
            return ok ? (200, [:], Data(#"{"/sys/livedata/pv_p":"2.5"}"#.utf8)) : (400, [:], Data("no session".utf8))
        }
        let client = makeClient()
        let live = try await client.vars(match: "livedata", cache: "ldata")
        XCTAssertEqual(live["/sys/livedata/pv_p"] as? String, "2.5")
        XCTAssertEqual(StubProtocol.requests.last?.url?.query, "match=livedata&fmt=obj&cache=ldata")
    }

    func testNameQueryWith400Throws() async {
        StubProtocol.handler = { req in
            req.url?.query == "login" ? (200, [:], Data()) : (400, [:], Data("bad".utf8))
        }
        let client = makeClient()
        do {
            _ = try await client.vars(names: ["/sys/pvs/flashwear_type_b"])
            XCTFail("expected error")
        } catch {
            XCTAssertEqual(error as? PVSError, .http(status: 400, body: "bad"))
        }
    }
}

final class CertificateTrustTests: XCTestCase {
    func testMismatchIsNotLatched() {
        let t = CertificateTrust(pinnedSHA256: "AA11")
        XCTAssertTrue(t.accept(fingerprint: "aa11"))
        XCTAssertNil(t.mismatch)
        XCTAssertFalse(t.accept(fingerprint: "bb22")) // gateway briefly serves another certificate
        XCTAssertNotNil(t.mismatch)
        XCTAssertEqual(t.observed, "bb22")
        XCTAssertTrue(t.accept(fingerprint: "aa11"))  // back to the pinned one: recovers by itself
        XCTAssertNil(t.mismatch)
        XCTAssertFalse(t.accept(fingerprint: "bb22"))
        t.resetMismatch() // done before every request
        XCTAssertNil(t.mismatch)
    }

    func testTrustOnFirstUse() {
        let t = CertificateTrust(pinnedSHA256: nil)
        XCTAssertTrue(t.accept(fingerprint: "cc33"))
        XCTAssertEqual(t.observed, "cc33")
        XCTAssertNil(t.mismatch)
    }
}
