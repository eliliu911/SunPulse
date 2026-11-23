import Foundation
import SunPulseDaemon

// SunPulse collector + local API.
//
//   swift run sunpulsed [path/to/config.json]
//
// Config: ~/Library/Application Support/SunPulse/config.json by default.
// PVS password: env SUNPULSE_PVS_PASSWORD or Keychain (service app.sunpulse, account pvs).
// Only reads from the gateway; never writes a variable.

let args = CommandLine.arguments
let url = args.count > 1 ? URL(fileURLWithPath: args[1]) : DaemonConfig.defaultURL
do {
    try await Daemon.run(configURL: url)
} catch {
    FileHandle.standardError.write(Data("sunpulsed: \(error)\n".utf8))
    exit(1)
}
