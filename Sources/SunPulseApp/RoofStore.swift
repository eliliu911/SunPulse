import Foundation
import SunPulseKit
import SunPulseStore

/// Roof hologram data in the shared database: imported once from files in the support folder
/// (`roof-layout.json`, `panel-orientation.json`), then edited only by the user's confirmations.
extension SiteStore {
    static var supportURL: URL { configURL.deletingLastPathComponent() }

    /// First run: the layout and the initial probabilities come from local files (never from code, so
    /// no site data lives in the repository); a `roof-layout.json` with a higher `version` replaces
    /// the stored layout, keeping the user's string membership. A newer `panel-orientation.json` (e.g. from the evening
    /// analysis) refreshes the probabilities of unconfirmed panels without moving confirmed ones.
    func importRoofSeedsIfNeeded() {
        guard let db else { return }
        let fm = FileManager.default
        let layoutURL = Self.supportURL.appendingPathComponent("roof-layout.json")
        if let data = try? Data(contentsOf: layoutURL), let layout = try? JSONDecoder().decode(RoofLayout.self, from: data) {
            let stored = try? db.roofLayout()
            if stored == nil {
                try? db.setRoofLayout(layout)
            } else if let stored, (layout.version ?? 0) > (stored.version ?? 0) {
                try? db.setRoofLayout(layout.replacing(stored)) // corrected seed (e.g. wall equipment order)
            }
        }
        defer { applyPanelCorrections(); reload(force: true) }
        let seedURL = Self.supportURL.appendingPathComponent("panel-orientation.json")
        guard let layout = try? db.roofLayout(), let data = try? Data(contentsOf: seedURL),
              let seed = try? JSONDecoder().decode(PanelOrientationSeed.self, from: data) else { return }
        let modified = ((try? fm.attributesOfItem(atPath: seedURL.path)[.modificationDate]) as? Date) ?? .distantPast
        let key = "roof.seedImported"
        let last = settings[key].flatMap(Double.init).map { Date(timeIntervalSince1970: $0) } ?? .distantPast
        let existing = (try? db.panelOrientations()) ?? []
        // Whole seconds: the stored stamp has no fraction, so a fractional mtime would re-import every launch.
        guard existing.isEmpty || modified.timeIntervalSince1970.rounded(.down) > last.timeIntervalSince1970 else { return }
        if existing.isEmpty {
            try? db.setPanelOrientations(seed.placements(layout: layout), source: seed.source)
        } else {
            // Probabilities of unconfirmed panels only; placements, confirmations and the source of
            // confirmed panels stay as the user left them.
            let p = Dictionary(seed.panels.map { ($0.serial, $0.p) }, uniquingKeysWith: { a, _ in a })
            try? db.setPanelOrientations(existing.filter { !$0.confirmed }.map { o in var o = o; if let v = p[o.serial] { o.probabilities = v }; return o },
                                         source: seed.source)
        }
        set(key, String(Int(modified.timeIntervalSince1970)))
    }

    /// User-confirmed corrections from `panel-corrections.json` (each applied once, after the seeds).
    private func applyPanelCorrections() {
        guard let db, let layout = try? db.roofLayout(),
              let data = try? Data(contentsOf: Self.supportURL.appendingPathComponent(PanelCorrections.fileName)) else { return }
        do {
            let file = try JSONDecoder().decode(PanelCorrections.self, from: data)
            for c in file.corrections {
                if case .refused(let why) = try db.applyPanelCorrection(c, layout: layout) {
                    NSLog("SunPulse: panel correction \(c.id) not applied: \(why)")
                }
            }
        } catch { NSLog("SunPulse: panel corrections: \(error)") }
    }

    func saveOrientations(_ rows: [PanelOrientation]) {
        try? db?.setPanelOrientations(rows)
        set([:]) // bumps the revision: other windows reload
    }
}

extension AppModel {
    /// The panel group whose name starts with the layout array name ("AR-03 西" for "AR-03").
    func group(forArray name: String) -> PanelGroup? { panelGroups.first { $0.name.hasPrefix(name) } }

    func facing(ofArray name: String) -> PanelOrientation.Facing? {
        roofLayout?.arrays.first { $0.group == name }.flatMap { PanelOrientation.Facing(azimuth: $0.azimuth) }
    }

    /// Each panel's facing from its current array (confirmed, or the most likely one).
    var panelFacings: [String: PanelOrientation.Facing] {
        var out: [String: PanelOrientation.Facing] = [:]
        for o in orientations { if let f = facing(ofArray: o.array) { out[o.serial] = f } }
        return out
    }

    /// Hot spots among these temperatures, each panel against its own facing.
    func hotSpots(_ temps: [String: Double]) -> HotSpots.Result {
        HotSpots.find(temps: temps, facing: panelFacings, delta: hotspotDeltaC)
    }

    /// Facing confidence: probability that the panel faces the way its current array does. Says
    /// nothing about which of the same-facing arrays or which slot (see `slotConfirmed`).
    func confidence(_ o: PanelOrientation) -> Double { facing(ofArray: o.array).map { o.probability($0) } ?? 0 }

    private func commit(_ rows: [PanelOrientation]) {
        orientations = rows.sorted { $0.serial < $1.serial }
        site.saveOrientations(orientations)
        // Confirmed panels also join the matching panel group (used by alerts and the table).
        for o in orientations where o.confirmed {
            if let g = group(forArray: o.array) { site.assign([o.serial], to: g.id) }
        }
    }

    func confirmPanel(_ serial: String) {
        commit(orientations.map { o in var o = o; if o.serial == serial { o.confirmed = true }; return o })
    }

    /// Confirms (or undoes) this panel's slot only; the row records "用户确认" / "用户撤销槽位确认"
    /// with the local time (stored data, not UI text).
    func setSlotConfirmed(_ serial: String, _ on: Bool) {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = siteTimeZone; f.dateFormat = "yyyy-MM-dd HH:mm"
        let source = (on ? "用户确认 " : "用户撤销槽位确认 ") + f.string(from: Date())
        site.setSlotConfirmed(serial, on, source: source)
        orientations = site.orientations
    }

    /// The slot can be confirmed: the panel has an array and a slot that exist in the layout.
    func canConfirmSlot(_ o: PanelOrientation) -> Bool { o.settingSlotConfirmed(true, layout: roofLayout) != nil }

    /// Moves the panel to `array`: it swaps places with the least likely unconfirmed panel there and
    /// is then confirmed.
    func movePanel(_ serial: String, to array: String) {
        guard let f = facing(ofArray: array),
              let rows = PanelOrientation.moving(orientations, serial: serial, to: array, facing: f) else { return }
        commit(rows)
    }

    func acceptHighConfidence(threshold: Double = 0.9) {
        commit(orientations.map { o in var o = o; if !o.confirmed && confidence(o) >= threshold { o.confirmed = true }; return o })
    }

    func clearConfirmations() {
        let confirmed = orientations.filter(\.confirmed).map(\.serial)
        site.assign(confirmed, to: nil)
        commit(orientations.map { o in var o = o; o.confirmed = false; o.slotConfirmed = false; o.arrayConfirmed = false; o.slotBasis = nil; return o })
    }
}
