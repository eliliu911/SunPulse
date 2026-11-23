import Darwin
import XCTest
@testable import SunPulseKit

final class InstanceLockTests: XCTestCase {
    func url() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("sunpulse-lock-\(UUID().uuidString)/test.lock")
    }

    func testAcquireReleaseAndSecondAcquireFails() throws {
        let u = url()
        let a = InstanceLock(url: u), b = InstanceLock(url: u)
        try a.acquire()
        XCTAssertTrue(a.isHeld)
        XCTAssertEqual(try String(contentsOf: u, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
                       String(getpid()))
        // flock locks belong to the open file description, so a second open in the same process
        // conflicts just like another process would.
        XCTAssertThrowsError(try b.acquire()) { error in
            XCTAssertEqual(error as? InstanceLock.Failure, .held(pid: getpid()))
        }
        XCTAssertFalse(b.isHeld)
        a.release()
        XCTAssertFalse(a.isHeld)
        XCTAssertNoThrow(try b.acquire())
        XCTAssertTrue(b.isHeld)
        b.release()
    }

    func testLockFileModeAndReacquire() throws {
        let u = url()
        let a = InstanceLock(url: u)
        try a.acquire()
        try a.acquire() // idempotent for the holder
        let mode = try FileManager.default.attributesOfItem(atPath: u.path)[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o600)
        a.release()
    }

    func testPortInUse() throws {
        let s = socket(AF_INET, SOCK_STREAM, 0)
        defer { close(s) }
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        _ = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            Darwin.bind(s, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        Darwin.listen(s, 1)
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(s, $0, &len) } }
        let port = Int(UInt16(bigEndian: addr.sin_port))
        XCTAssertTrue(PortCheck.inUse(host: "127.0.0.1", port: port))
    }
}
