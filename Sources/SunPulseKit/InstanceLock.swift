import Darwin
import Foundation

/// Single-instance guard: an exclusive, non-blocking `flock` on a file in the SunPulse support
/// directory. The kernel drops the lock when the process exits, even on a crash, so a stale lock
/// file never blocks the next start. The holder writes its pid into the file.
public final class InstanceLock: @unchecked Sendable {
    public enum Failure: Error, CustomStringConvertible, Equatable {
        /// Another process holds the lock; `pid` as written in the file, if readable.
        case held(pid: Int32?)
        case cannotOpen(path: String, errno: Int32)
        public var description: String {
            switch self {
            case .held(let pid): "lock held by pid \(pid.map(String.init) ?? "?")"
            case .cannotOpen(let path, let e): "cannot open \(path): \(String(cString: strerror(e)))"
            }
        }
    }

    public let url: URL
    private var fd: Int32 = -1

    public init(url: URL) { self.url = url }

    public static func supportFile(_ name: String) -> URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("SunPulse", isDirectory: true).appendingPathComponent(name)
    }

    public var isHeld: Bool { fd >= 0 }

    /// Takes the lock or throws `.held(pid:)` immediately.
    public func acquire() throws {
        guard fd < 0 else { return }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let f = open(url.path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        guard f >= 0 else { throw Failure.cannotOpen(path: url.path, errno: errno) }
        guard flock(f, LOCK_EX | LOCK_NB) == 0 else {
            let pid = Self.readPID(f)
            close(f)
            throw Failure.held(pid: pid)
        }
        ftruncate(f, 0)
        let text = "\(getpid())\n"
        _ = text.withCString { pwrite(f, $0, strlen($0), 0) }
        fd = f
    }

    /// Releases the lock (also happens automatically at process exit).
    public func release() {
        guard fd >= 0 else { return }
        ftruncate(fd, 0)
        flock(fd, LOCK_UN)
        close(fd)
        fd = -1
    }

    deinit { release() }

    private static func readPID(_ f: Int32) -> Int32? {
        var buf = [UInt8](repeating: 0, count: 32)
        let n = pread(f, &buf, buf.count - 1, 0)
        guard n > 0 else { return nil }
        return Int32(String(decoding: buf[0..<n], as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
    }
}

public enum PortCheck {
    /// True if something already listens on `host:port` (we cannot bind it).
    public static func inUse(host: String, port: Int) -> Bool {
        let s = socket(AF_INET, SOCK_STREAM, 0)
        guard s >= 0 else { return false }
        defer { close(s) }
        // Same as the server's bind: TIME_WAIT leftovers from a previous run do not count as "in use".
        var one: Int32 = 1
        setsockopt(s, SOL_SOCKET, SO_REUSEADDR, &one, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = in_port_t(UInt16(port).bigEndian)
        addr.sin_addr.s_addr = inet_addr(host == "localhost" ? "127.0.0.1" : host)
        let r = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(s, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        return r != 0 && errno == EADDRINUSE
    }
}
