import Foundation
import SunPulseKit
import SunPulseStore

/// The app's handle on the settings table in the shared database (sunpulsed reads the same table
/// and reloads on change). Secrets are not stored here.
@MainActor
final class SiteStore {
    static let shared = SiteStore()

    private(set) var db: SunPulseDatabase?
    private(set) var settings = SiteSettings()
    private(set) var groups: [PanelGroup] = []
    private(set) var roofLayout: RoofLayout?
    private(set) var orientations: [PanelOrientation] = []
    private(set) var revision: Int64 = -1
    var lastError: String?

    /// Dev / debug builds never touch the installed app's database or config: they get their own
    /// folder ("SunPulse Dev"), so testing cannot change the user's site settings.
    static var supportFolder: String {
        #if DEBUG || SUNPULSE_DEV
        if ScreenshotDemo.isOn { return "SunPulse Demo" } // made-up site from `sunpulse-stress --screenshot`
        return "SunPulse Dev"
        #else
        return "SunPulse"
        #endif
    }

    static var configURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(supportFolder).appendingPathComponent("config.json")
    }

    /// Database path: config.json may name another file (`databasePath`); otherwise the default.
    static var databasePath: String {
        if let data = try? Data(contentsOf: configURL),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let p = obj["databasePath"] as? String, !p.isEmpty { return p }
        return configURL.deletingLastPathComponent().appendingPathComponent("sunpulse.sqlite").path
    }

    private init() {
        do {
            try FileManager.default.createDirectory(at: Self.configURL.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            db = try SunPulseDatabase(path: Self.databasePath)
        } catch {
            lastError = "\(error)"
            NSLog("SunPulse: cannot open settings database: \(error)")
        }
        reload(force: true)
    }

    /// Re-reads when the revision changed (sunpulsed or another window wrote). Returns true if it did.
    @discardableResult
    func reload(force: Bool = false) -> Bool {
        guard let db else { return false }
        let r = (try? db.settingsRevision()) ?? 0
        guard force || r != revision else { return false }
        // Everything is read first and replaces the current state only if all reads succeed. On a
        // failure the last good state stays and the revision is not advanced, so the next reload
        // tries again. The revision comes from the same read as the values (and is taken before
        // the other reads, so a change in between is picked up next time).
        do {
            let snap = try db.settingsSnapshot()
            let g = try db.panelGroups(), layout = try db.roofLayout(), o = try db.panelOrientations()
            revision = snap.revision
            settings = SiteSettings(snap.values)
            groups = g; roofLayout = layout; orientations = o
            return true
        } catch {
            lastError = "\(error)"
            NSLog("SunPulse: settings reload failed, keeping the previous state: \(error)")
            return false
        }
    }

    func set(_ changes: [String: String?]) {
        guard let db else { return }
        do { try db.setSettings(changes); reload(force: true) } catch { lastError = "\(error)" }
    }

    func set(_ key: String, _ value: String?) { set([key: value]) }

    func observedMaxKW() -> Double? { try? db?.maxPVKW(since: Date().addingTimeInterval(-90 * 86_400)) }

    // MARK: Groups

    func addGroup(name: String, orientation: String?) {
        write { _ = try $0.addPanelGroup(name: name, orientation: orientation) }; reload(force: true); bump()
    }
    func updateGroup(_ g: PanelGroup) { write { try $0.updatePanelGroup(g) }; reload(force: true); bump() }
    func deleteGroup(_ id: Int64) { write { try $0.deletePanelGroup(id: id) }; reload(force: true); bump() }
    func assign(_ serials: [String], to group: Int64?) { write { try $0.assignPanels(serials, to: group) }; bump() }
    func setSlotConfirmed(_ serial: String, _ on: Bool, source: String) {
        write { try $0.setSlotConfirmed(serial: serial, on, source: source) }; reload(force: true)
    }
    /// A failed write is kept in `lastError` (shown as a banner) instead of being dropped.
    private func write(_ body: (SunPulseDatabase) throws -> Void) {
        guard let db else { lastError = "database not open"; return }
        do { try body(db) } catch { lastError = "\(error)"; NSLog("SunPulse: write failed: \(error)") }
    }
    private func bump() { set([:]) } // revision change → other windows / sunpulsed notice

    // MARK: UI preferences (menu bar, appearance)

    /// Views bind these through @AppStorage; the database is the stored copy. At launch the
    /// database wins (DB → UserDefaults); afterwards changes made in the UI are written back.
    static var prefKeys: [String] { MenuBarKeys.all + [Appearance.storageKey] }

    func loadPrefsIntoDefaults(_ d: UserDefaults = .standard) {
        for k in Self.prefKeys {
            let key = k == Appearance.storageKey ? SiteSettings.Key.appearance : k
            guard let v = settings[key] else { continue }
            if let b = Bool(v) { d.set(b, forKey: k) } else if let i = Int(v) { d.set(i, forKey: k) } else { d.set(v, forKey: k) }
        }
    }

    func savePrefsFromDefaults(_ d: UserDefaults = .standard) {
        var changes: [String: String?] = [:]
        for k in Self.prefKeys {
            let key = k == Appearance.storageKey ? SiteSettings.Key.appearance : k
            guard let raw = d.object(forKey: k) else { continue }
            let v = (raw as? Bool).map { $0 ? "true" : "false" } ?? "\(raw)"
            if settings[key] != v { changes[key] = v }
        }
        if !changes.isEmpty { set(changes) }
    }

    // MARK: One-time import of the app's old UserDefaults

    /// config.json of earlier builds (same import sunpulsed does; whichever runs first).
    func importConfigOnce() {
        guard db != nil, settings[SiteSettings.Key.importedConfig] == nil else { return }
        let obj = (try? Data(contentsOf: Self.configURL))
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        set(SiteSettings.fromLegacyConfig(obj).filter { settings[$0.key] == nil })
    }

    /// Records whether a password / token file exists (never their contents).
    func refreshSecretFlags() {
        func nonEmpty(_ u: URL) -> Bool {
            ((try? FileManager.default.attributesOfItem(atPath: u.path)[.size]) as? NSNumber)?.intValue ?? 0 > 0
        }
        // Only ever raise the password flag here: an older setup may keep it in the Keychain, which
        // sunpulsed checks (and records) itself.
        var changes: [String: String?] = [:]
        if nonEmpty(PasswordFile.defaultURL), settings[SiteSettings.Key.passwordSet] != "1" { changes[SiteSettings.Key.passwordSet] = "1" }
        let tk = nonEmpty(TokenFile.defaultURL) ? "1" : "0"
        if settings[SiteSettings.Key.tokenSet] != tk { changes[SiteSettings.Key.tokenSet] = tk }
        if !changes.isEmpty { set(changes) }
    }

    func importAppDefaultsOnce(_ d: UserDefaults = .standard) {
        importConfigOnce()
        if let db, (try? db.importSiteSeed(from: Self.configURL.deletingLastPathComponent().appendingPathComponent(SiteSeed.fileName))) == true {
            reload(force: true)
        }
        refreshSecretFlags()
        guard db != nil, settings[SiteSettings.Key.importedApp] == nil else { return }
        typealias K = SiteSettings.Key
        var out: [String: String?] = [K.importedApp: "1"]
        func keep(_ key: String, _ value: String?) { if settings[key] == nil, let value { out[key] = value } }
        keep(K.ratedKW, SiteSettings.importedRatedKW(d.object(forKey: "ratedKW") as? Double).map(SiteSettings.text))
        keep(K.latitude, (d.object(forKey: "latitude") as? Double).map(SiteSettings.coordinateText))
        keep(K.longitude, (d.object(forKey: "longitude") as? Double).map(SiteSettings.coordinateText))
        keep(K.refreshSeconds, (d.object(forKey: "refreshSeconds") as? Double).map(SiteSettings.text))
        keep(K.panelLowPercent, (d.object(forKey: "panelLowPercent") as? Double).map(SiteSettings.text))
        keep(K.appearance, d.string(forKey: Appearance.storageKey))
        keep(K.updateSource, d.string(forKey: "updateSourcePath"))
        for k in MenuBarKeys.all { keep(k, d.object(forKey: k).map { "\($0)" }) }
        set(out)
        reload(force: true)
    }
}
