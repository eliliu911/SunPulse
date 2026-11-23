import Foundation
import SunPulseDaemon
import SunPulseKit

// SunPulse collector + local API.
//
//   swift run sunpulsed [path/to/config.json]
//
// Config: ~/Library/Application Support/SunPulse/config.json by default.
// PVS password: env SUNPULSE_PVS_PASSWORD, else pvs-password (written by the app), else Keychain.
// Under the app's LaunchAgent it runs with --launchd and logs to ~/Library/Logs/SunPulse.
// Only reads from the gateway; never writes a variable.

let underLaunchd = CommandLine.arguments.contains(LaunchAgent.launchdFlag)
let args = CommandLine.arguments.filter { $0 != LaunchAgent.launchdFlag }
let url = args.count > 1 ? URL(fileURLWithPath: args[1]) : DaemonConfig.defaultURL

// Under launchd (the app's LaunchAgent): log to ~/Library/Logs/SunPulse/sunpulsed{,.err}.log.
if underLaunchd {
    try? FileManager.default.createDirectory(at: LaunchAgent.logDirectory, withIntermediateDirectories: true)
    freopen(LaunchAgent.logURL.path, "a", stdout)
    freopen(LaunchAgent.errorLogURL.path, "a", stderr)
    setvbuf(stdout, nil, _IOLBF, 0)
    setvbuf(stderr, nil, _IOLBF, 0)
}

func fail(_ message: String, code: LaunchAgent.Exit = .failure) -> Never {
    let stamp = ISO8601DateFormatter().string(from: Date())
    FileHandle.standardError.write(Data("\(stamp) sunpulsed: \(message)\n".utf8))
    exit(code.rawValue)
}

// Single instance: ~/Library/Application Support/SunPulse/sunpulsed.lock (flock, holds our pid).
let lock = InstanceLock(url: InstanceLock.supportFile("sunpulsed.lock"))
do { try lock.acquire() } catch InstanceLock.Failure.held(let pid) {
    // Exit 0: launchd must not keep retrying while another instance serves.
    fail("另一个 sunpulsed 正在运行（pid \(pid.map(String.init) ?? "?")） / another sunpulsed is already running (pid \(pid.map(String.init) ?? "?"))",
         code: .notConfigured)
} catch {
    fail("\(error)")
}

do {
    try await Daemon.run(configURL: url)
} catch let e as DaemonError where e.notConfigured {
    fail(e.description, code: .notConfigured)
} catch {
    fail("\(error)")
}
