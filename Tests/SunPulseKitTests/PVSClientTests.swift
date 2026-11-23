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

final class PVSClientTests: XCTestCase {
    private func makeClient() -> PVSClient {
        StubProtocol.requests = []
        return PVSClient(configuration: PVSConfiguration(baseURL: URL(string: "https://pvs.test")!, password: "x"),
                         protocolClasses: [StubProtocol.self])
    }

    override func tearDown() { StubProtocol.handler = nil }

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

        let reqs = StubProtocol.requests
        XCTAssertEqual(reqs.filter { $0.url?.query == "login" }.count, 1, "400 without a session hint must not re-login")
        XCTAssertTrue(reqs[0].value(forHTTPHeaderField: "Authorization")?.hasPrefix("Basic ") == true)
        for r in reqs.dropFirst() { XCTAssertEqual(r.value(forHTTPHeaderField: "Cookie"), "session=abc123") }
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
