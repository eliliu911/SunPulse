import Foundation
import SunPulseDaemon
import SunPulseKit

// SunPulse collector + local API.
//
//   swift run sunpulsed [path/to/config.json]
//
// Config: ~/Library/Application Support/SunPulse/config.json by default.
// PVS password: env SUNPULSE_PVS_PASSWORD or Keychain (service app.sunpulse, account pvs).
// Only reads from the gateway; never writes a variable.

let args = CommandLine.arguments
let url = args.count > 1 ? URL(fileURLWithPath: args[1]) : DaemonConfig.defaultURL

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("sunpulsed: \(message)\n".utf8))
    exit(1)
}

// Single instance: ~/Library/Application Support/SunPulse/sunpulsed.lock (flock, holds our pid).
let lock = InstanceLock(url: InstanceLock.supportFile("sunpulsed.lock"))
do { try lock.acquire() } catch InstanceLock.Failure.held(let pid) {
    fail("另一个 sunpulsed 正在运行（pid \(pid.map(String.init) ?? "?")） / another sunpulsed is already running (pid \(pid.map(String.init) ?? "?"))")
} catch {
    fail("\(error)")
}

do {
    try await Daemon.run(configURL: url)
} catch {
    FileHandle.standardError.write(Data("sunpulsed: \(error)\n".utf8))
    exit(1)
}
