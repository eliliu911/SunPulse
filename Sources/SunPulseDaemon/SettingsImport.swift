import Foundation
import SunPulseKit
import SunPulseStore

/// One-time move of site configuration from config.json (earlier builds) into the settings table.
/// The file is left in place (it may still carry `databasePath`); its site keys are ignored after.
public enum SettingsImport {
    public static func importConfigOnce(db: SunPulseDatabase, configURL: URL) throws {
        let current = SiteSettings(try db.settings())
        guard current[SiteSettings.Key.importedConfig] == nil else { return }
        guard let data = try? Data(contentsOf: configURL),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            try db.setSettings([SiteSettings.Key.importedConfig: "1"])
            return
        }
        // Keys already in the table (e.g. set by the app first) win over the file.
        let incoming = SiteSettings.fromLegacyConfig(obj).filter { current[$0.key] == nil }
        try db.setSettings(incoming)
    }
}
