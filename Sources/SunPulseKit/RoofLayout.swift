import Foundation

/// The site's roof as drawn on the drone photo, in photo pixels. Lives in the database (`roof_layout`),
/// imported once from `roof-layout.json` in the app's support folder; nothing site-specific is in code.
public struct RoofLayout: Codable, Sendable, Equatable {
    public struct Point: Codable, Sendable, Equatable {
        public var x: Double, y: Double
        public init(_ x: Double, _ y: Double) { self.x = x; self.y = y }
        public init(from decoder: Decoder) throws {
            var c = try decoder.unkeyedContainer()
            x = try c.decode(Double.self); y = try c.decode(Double.self)
        }
        public func encode(to encoder: Encoder) throws {
            var c = encoder.unkeyedContainer(); try c.encode(x); try c.encode(y)
        }
    }
    public struct Segment: Codable, Sendable, Equatable { public var from: Point; public var to: Point }
    public struct ArraySlots: Codable, Sendable, Equatable {
        /// Panel group name prefix, e.g. "AR-03" (matched against `panel_group.name`).
        public var group: String
        /// Direction the panels face, degrees clockwise from north.
        public var azimuth: Double
        public var slots: [Point]
        public init(group: String, azimuth: Double, slots: [Point]) { self.group = group; self.azimuth = azimuth; self.slots = slots }
    }
    /// A box on a wall (sub-panel, PVS6, AC disconnect, main panel). `kind` names it for the UI.
    public struct Equipment: Codable, Sendable, Equatable {
        public var kind: String
        public var at: Point
        /// Offset in metres after converting `at` (e.g. to sit on the outside of the wall).
        public var dx: Double?
        public var dy: Double?
        public var zLow: Double
        public var zHigh: Double
        public var halfWidth: Double?
        public var halfDepth: Double?
        public var wall: String?
        /// Ratings from the drawings for the callout, per language ("zh-Hans", "en"): one string per line.
        public var note: [String: [String]]?
        /// A conduit comes down the wall from the roof into the top of this box (other than the
        /// junction-box trunk, which is drawn from the circuits).
        public var conduitFromRoof: Bool?
    }
    public struct JunctionBox: Codable, Sendable, Equatable { public var at: Point; public var z: Double }
    /// A string of panels: arrays in wiring order; `conduits[i]` runs from `arrays[i]` to the next
    /// array, and the one after the last array to the junction box. `panels` (serials) overrides
    /// the by-array membership once the user has confirmed it.
    public struct Circuit: Codable, Sendable, Equatable {
        public var name: String
        public var arrays: [String]
        public var conduits: [[Point]]
        public var panels: [String]?
        public var inferred: Bool?
    }

    /// Photo pixel that is the world origin, and pixels per metre: x = (px − ox) / s, y = −(py − oy) / s.
    public var origin: Point
    public var pixelsPerMeter: Double
    public var outline: [Point]
    public var ridges: [Segment]
    public var eaveHeight: Double
    public var ridgeHeight: Double
    public var panelBaseHeight: Double
    public var panelLength: Double
    public var panelWidth: Double
    public var tilt: Double
    public var arrays: [ArraySlots]
    public var junctionBox: JunctionBox?
    public var conduitHeight: Double?
    public var equipment: [Equipment]?
    public var circuits: [Circuit]?
    /// Main-panel AC voltage, for amps = W / V on the circuit card.
    public var acVolts: Double?
    /// Heights (m) at which the trunk runs between consecutive wall boxes (sub-panel → disconnect →
    /// main panel); default 0.2 m below the lower box.
    public var trunkLevels: [Double]?
    /// Seed revision: a `roof-layout.json` with a higher version replaces the stored layout.
    public var version: Int?

    public init(origin: Point, pixelsPerMeter: Double, outline: [Point], ridges: [Segment], eaveHeight: Double, ridgeHeight: Double,
                panelBaseHeight: Double, panelLength: Double, panelWidth: Double, tilt: Double, arrays: [ArraySlots],
                junctionBox: JunctionBox? = nil, conduitHeight: Double? = nil, equipment: [Equipment]? = nil,
                circuits: [Circuit]? = nil, acVolts: Double? = nil) {
        self.origin = origin; self.pixelsPerMeter = pixelsPerMeter; self.outline = outline; self.ridges = ridges
        self.eaveHeight = eaveHeight; self.ridgeHeight = ridgeHeight; self.panelBaseHeight = panelBaseHeight
        self.panelLength = panelLength; self.panelWidth = panelWidth; self.tilt = tilt; self.arrays = arrays
        self.junctionBox = junctionBox; self.conduitHeight = conduitHeight; self.equipment = equipment
        self.circuits = circuits; self.acVolts = acVolts
    }

    /// A newer seed replacing `old`: keeps what the user decided (string membership).
    public func replacing(_ old: RoofLayout) -> RoofLayout {
        var new = self
        if let oldCircuits = old.circuits, var circuits = new.circuits {
            for i in circuits.indices {
                if let kept = oldCircuits.first(where: { $0.name == circuits[i].name })?.panels { circuits[i].panels = kept }
            }
            new.circuits = circuits
        }
        return new
    }

    /// Callout lines in `language` ("zh-Hans", "en"), falling back to English, then any.
    public static func noteLines(_ note: [String: [String]]?, language: String) -> [String] {
        guard let note else { return [] }
        let lang = language.hasPrefix("zh") ? "zh-Hans" : "en"
        return note[lang] ?? note["en"] ?? note.values.first ?? []
    }

    /// World metres (x east, y north) for a photo pixel.
    public func world(_ p: Point) -> (x: Double, y: Double) {
        ((p.x - origin.x) / pixelsPerMeter, -(p.y - origin.y) / pixelsPerMeter)
    }
}

/// Where a panel sits and how sure we are of its array. `p` is [south, west, east, north].
public struct PanelOrientation: Codable, Sendable, Equatable, Identifiable {
    public var id: String { serial }
    public var serial: String
    public var probabilities: [Double]
    /// Array (panel group name prefix, e.g. "AR-03") and slot index in that array's layout.
    public var array: String
    public var slot: Int
    /// The user confirmed the panel's facing / array (the power curve can tell facings apart).
    public var confirmed: Bool
    /// The user also confirmed which slot it is in. Arrays facing the same way, and the order of
    /// panels on one slope, look the same to the sun: only shading clues or the user can tell.
    public var slotConfirmed: Bool
    /// The user confirmed which of the same-facing arrays it belongs to (e.g. AR-01 vs AR-02),
    /// without confirming the slot. A confirmed slot implies this too (see `arrayIsConfirmed`).
    public var arrayConfirmed: Bool
    /// Why an unconfirmed slot was chosen: nil = placeholder, `SlotBasis.shading` = inferred
    /// from the order in which shadows reach the panels, `SlotBasis.shadeGeometry` = inferred from a
    /// ray-traced model of the neighbouring building fitted to the shadow times (and a photo).
    public var slotBasis: String?
    public enum SlotBasis {
        public static let shading = "shading"
        public static let shadeGeometry = "shade-geometry"
    }
    public var arrayIsConfirmed: Bool { arrayConfirmed || slotConfirmed }

    public init(serial: String, probabilities: [Double], array: String, slot: Int, confirmed: Bool = false, slotConfirmed: Bool = false,
                arrayConfirmed: Bool = false, slotBasis: String? = nil) {
        self.serial = serial; self.probabilities = probabilities; self.array = array; self.slot = slot; self.confirmed = confirmed
        self.slotConfirmed = slotConfirmed; self.arrayConfirmed = arrayConfirmed; self.slotBasis = slotBasis
    }
    private enum CodingKeys: String, CodingKey { case serial, probabilities, array, slot, confirmed, slotConfirmed, arrayConfirmed, slotBasis }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        serial = try c.decode(String.self, forKey: .serial); probabilities = try c.decode([Double].self, forKey: .probabilities)
        array = try c.decode(String.self, forKey: .array); slot = try c.decode(Int.self, forKey: .slot)
        confirmed = try c.decode(Bool.self, forKey: .confirmed)
        slotConfirmed = try c.decodeIfPresent(Bool.self, forKey: .slotConfirmed) ?? false
        arrayConfirmed = try c.decodeIfPresent(Bool.self, forKey: .arrayConfirmed) ?? false
        slotBasis = try c.decodeIfPresent(String.self, forKey: .slotBasis)
    }

    public enum Facing: Int, CaseIterable, Sendable { case south, west, east, north
        public init?(azimuth: Double) {
            switch (Int(azimuth.rounded()) % 360 + 360) % 360 {
            case 135...225: self = .south
            case 226...315: self = .west
            case 45...134: self = .east
            default: self = .north
            }
        }
    }
    public func probability(_ f: Facing) -> Double { f.rawValue < probabilities.count ? probabilities[f.rawValue] : 0 }

    /// This row with its slot confirmed (`true`) or back to inferred (`false`); nil when the slot is
    /// not in `layout` or nothing would change. A confirmed slot also confirms the facing and the
    /// array; undoing it keeps both (the array stays the user's word) and the earlier `slotBasis`.
    public func settingSlotConfirmed(_ on: Bool, layout: RoofLayout?) -> PanelOrientation? {
        guard !array.isEmpty, let a = layout?.arrays.first(where: { $0.group == array }), a.slots.indices.contains(slot),
              slotConfirmed != on else { return nil }
        var o = self
        o.slotConfirmed = on
        o.confirmed = true; o.arrayConfirmed = true
        return o
    }

    /// Moves `serial` into `array` (facing `facing`): it swaps places with the least likely
    /// unconfirmed panel there and is confirmed. nil when there is nothing to swap with.
    public static func moving(_ rows: [PanelOrientation], serial: String, to array: String, facing: Facing) -> [PanelOrientation]? {
        var rows = rows
        guard let i = rows.firstIndex(where: { $0.serial == serial }), rows[i].array != array else { return nil }
        let candidates = rows.indices.filter { rows[$0].array == array && !rows[$0].confirmed }
        guard let j = candidates.min(by: { rows[$0].probability(facing) < rows[$1].probability(facing) }) else { return nil }
        let (a, s) = (rows[i].array, rows[i].slot)
        rows[i].array = rows[j].array; rows[i].slot = rows[j].slot; rows[i].confirmed = true
        rows[j].array = a; rows[j].slot = s
        // The array is the user's word; which slot each ends up in is not.
        rows[i].slotConfirmed = false; rows[j].slotConfirmed = false
        rows[i].arrayConfirmed = true; rows[j].arrayConfirmed = false
        rows[i].slotBasis = nil; rows[j].slotBasis = nil
        return rows
    }
}

/// Seed file for `panel_orientation` (`panel-orientation.json`): probabilities per serial, with an
/// optional array / slot (otherwise placed by the most likely orientation).
public struct PanelOrientationSeed: Codable, Sendable {
    public struct Entry: Codable, Sendable { public var serial: String; public var p: [Double]; public var array: String?; public var slot: Int? }
    public var source: String?
    public var panels: [Entry]

    /// Places every panel: given array / slot first, then the most likely orientation with free
    /// slots, in label (serial) order — the slot order within an array is a placeholder.
    public func placements(layout: RoofLayout) -> [PanelOrientation] {
        var free: [String: [Int]] = Dictionary(uniqueKeysWithValues: layout.arrays.map { ($0.group, Array($0.slots.indices)) })
        var out: [PanelOrientation] = []
        var rest: [Entry] = []
        for e in panels.sorted(by: { $0.serial < $1.serial }) {
            if let a = e.array, let s = e.slot, let i = free[a]?.firstIndex(of: s) {
                free[a]!.remove(at: i); out.append(PanelOrientation(serial: e.serial, probabilities: e.p, array: a, slot: s))
            } else { rest.append(e) }
        }
        // Most confident first, so the clear cases get their orientation.
        for e in rest.sorted(by: { ($0.p.max() ?? 0) > ($1.p.max() ?? 0) }) {
            let ranked = PanelOrientation.Facing.allCases.sorted { (e.p[safe: $0.rawValue] ?? 0) > (e.p[safe: $1.rawValue] ?? 0) }
            var placed = false
            for f in ranked {
                if let arr = layout.arrays.first(where: { PanelOrientation.Facing(azimuth: $0.azimuth) == f && !(free[$0.group] ?? []).isEmpty }) {
                    let s = free[arr.group]!.removeFirst()
                    out.append(PanelOrientation(serial: e.serial, probabilities: e.p, array: arr.group, slot: s)); placed = true; break
                }
            }
            if !placed, let arr = layout.arrays.first(where: { !(free[$0.group] ?? []).isEmpty }) {
                let s = free[arr.group]!.removeFirst()
                out.append(PanelOrientation(serial: e.serial, probabilities: e.p, array: arr.group, slot: s))
            }
        }
        return out
    }
}

extension Array {
    /// nil when out of range.
    public subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}

/// Placements the user confirmed outside the app (`panel-corrections.json` in the support folder),
/// e.g. after an analysis of the power curves. Each correction is applied once, located by serial;
/// applying it again gives the same rows. No site data lives in code: the file names the panels.
public struct PanelCorrections: Codable, Sendable {
    public static let fileName = "panel-corrections.json"
    public struct Move: Codable, Sendable, Equatable {
        public var serial: String
        public var array: String
        public var slot: Int
        /// New orientation probabilities [south, west, east, north]; kept when absent.
        public var p: [Double]?
        /// false = the user confirms the array only; the slot stays a placeholder (default true:
        /// the exact slot is confirmed).
        public var slotConfirmed: Bool?
        /// Why the placeholder slot was chosen (`PanelOrientation.SlotBasis`), when not confirmed.
        public var slotBasis: String?
        public init(serial: String, array: String, slot: Int, p: [Double]? = nil, slotConfirmed: Bool? = nil, slotBasis: String? = nil) {
            self.serial = serial; self.array = array; self.slot = slot; self.p = p
            self.slotConfirmed = slotConfirmed; self.slotBasis = slotBasis
        }
    }
    public struct Correction: Codable, Sendable, Equatable {
        /// Stable name, recorded once applied (setting `roof.correction.<id>`).
        public var id: String
        /// Recorded on the rows it moves, e.g. "用户确认 2026-11-24".
        public var source: String
        public var panels: [Move]
        public init(id: String, source: String, panels: [Move]) { self.id = id; self.source = source; self.panels = panels }

        public enum Problem: Error, Equatable {
            case unknownSerial(String), unknownSlot(String, Int), slotTaken(String, Int), duplicate(String)
            /// For logs: serials shortened to their last 4 characters.
            public var summary: String {
                switch self {
                case .unknownSerial(let s): "unknown panel …\(s.suffix(4))"
                case .duplicate(let s): "panel …\(s.suffix(4)) listed twice"
                case .unknownSlot(let a, let i): "no slot \(i) in \(a)"
                case .slotTaken(let a, let i): "slot \(i) in \(a) stays taken"
                }
            }
        }

        /// The rows after this correction: each named panel moves to its array / slot; its facing
        /// and array are confirmed, and its slot unless the move says `slotConfirmed: false`. Refused (nothing changes) when a serial is unknown, the slot is not in the
        /// layout, or the slot stays held by a panel this correction does not move.
        public func applied(to rows: [PanelOrientation], layout: RoofLayout) -> Result<[PanelOrientation], Problem> {
            var rows = rows
            var moving = Set<String>(), targets = Set<String>()
            for m in panels where !moving.insert(m.serial).inserted { return .failure(.duplicate(m.serial)) }
            for m in panels {
                guard rows.contains(where: { $0.serial == m.serial }) else { return .failure(.unknownSerial(m.serial)) }
                guard let a = layout.arrays.first(where: { $0.group == m.array }), a.slots.indices.contains(m.slot) else {
                    return .failure(.unknownSlot(m.array, m.slot))
                }
                guard targets.insert("\(m.array)#\(m.slot)").inserted,
                      !rows.contains(where: { !moving.contains($0.serial) && $0.array == m.array && $0.slot == m.slot }) else {
                    return .failure(.slotTaken(m.array, m.slot))
                }
            }
            for m in panels {
                let i = rows.firstIndex { $0.serial == m.serial }!
                let exact = m.slotConfirmed ?? true
                rows[i].array = m.array; rows[i].slot = m.slot; rows[i].confirmed = true; rows[i].arrayConfirmed = true
                rows[i].slotConfirmed = exact; rows[i].slotBasis = exact ? nil : m.slotBasis
                if let p = m.p { rows[i].probabilities = p }
            }
            return .success(rows)
        }
    }
    public var corrections: [Correction]
    public init(corrections: [Correction]) { self.corrections = corrections }
}
