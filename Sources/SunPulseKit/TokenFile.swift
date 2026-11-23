import Foundation

/// The local API bearer token, stored in `~/Library/Application Support/SunPulse/api-token`
/// (directory 0700, file 0600). Shared by sunpulsed (writer) and the app (reader).
public struct TokenFile: Sendable {
    public let url: URL

    public init(url: URL = TokenFile.defaultURL) { self.url = url }

    public static var defaultURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("SunPulse/api-token")
    }

    /// nil when the file does not exist or is empty.
    public func read() throws -> String? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let token = try String(contentsOf: url, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        return token.isEmpty ? nil : token
    }

    /// Atomic write: temp file created 0600 in the same directory, then rename(2).
    public func write(_ token: String) throws {
        let fm = FileManager.default
        let dir = url.deletingLastPathComponent()
        try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
        let tmp = dir.appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).tmp")
        guard fm.createFile(atPath: tmp.path, contents: Data((token + "\n").utf8),
                            attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: tmp.path])
        }
        guard rename(tmp.path, url.path) == 0 else {
            let err = errno
            try? fm.removeItem(at: tmp)
            throw POSIXError(POSIXErrorCode(rawValue: err) ?? .EIO)
        }
    }

    /// Existing token, else a one-time migration value (e.g. the old Keychain token), else a new
    /// random 32-byte hex token. Whatever is returned has been written to the file.
    public func loadOrCreate(migrating legacy: () -> String? = { nil }) throws -> String {
        if let t = try read() { return t }
        let token = legacy().flatMap { $0.isEmpty ? nil : $0 } ?? Self.generate()
        try write(token)
        return token
    }

    public static func generate() -> String {
        var g = SystemRandomNumberGenerator()
        return (0..<32).map { _ in String(format: "%02x", UInt8.random(in: .min ... .max, using: &g)) }.joined()
    }
}
