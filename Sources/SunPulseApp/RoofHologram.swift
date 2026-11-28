import AppKit
import SwiftUI
import SunPulseClient
import SunPulseKit

// Roof hologram: a hand-rolled 3D projection drawn with Canvas (no SceneKit). World metres: x east,
// y north, z up. The site's roof (outline, ridges, panel slots, gateway) comes from the database.

/// Localized text for a key built at run time (keys listed in the catalog).
func LD(_ key: String) -> String { String(localized: String.LocalizationValue(key), bundle: .module) }

// MARK: - Math

struct V3 { var x, y, z: Double
    static func + (a: V3, b: V3) -> V3 { V3(x: a.x + b.x, y: a.y + b.y, z: a.z + b.z) }
    static func * (a: V3, k: Double) -> V3 { V3(x: a.x * k, y: a.y * k, z: a.z * k) }
    func lerp(_ b: V3, _ t: Double) -> V3 { V3(x: x + (b.x - x) * t, y: y + (b.y - y) * t, z: z + (b.z - z) * t) }
}

struct RoofCamera: Equatable {
    var yaw: Double, pitch: Double, zoom: Double
    static let perspective = RoofCamera(yaw: 0.6, pitch: 0.9, zoom: 1)
    static let top = RoofCamera(yaw: 0, pitch: .pi / 2, zoom: 1)
    static let pitchRange = 0.22...(Double.pi / 2)
    static let zoomRange = 0.6...2.4

    /// Screen point and depth (larger = farther) of a world point.
    func project(_ p: V3, _ size: CGSize) -> (CGPoint, Double) {
        let xr = p.x * cos(yaw) - p.y * sin(yaw)
        let yr = p.x * sin(yaw) + p.y * cos(yaw)
        let up = yr * sin(pitch) + p.z * cos(pitch)
        let depth = yr * cos(pitch) - p.z * sin(pitch)
        let s = min(size.width, size.height) / 21 * zoom
        let k = 55 / (55 + depth)
        return (CGPoint(x: size.width / 2 + xr * s * k, y: 0.53 * size.height - up * s * k), depth)
    }
    func pt(_ p: V3, _ size: CGSize) -> CGPoint { project(p, size).0 }
}

/// Mutable camera state advanced inside the draw loop (kept out of SwiftUI's diffing).
final class RoofCameraBox {
    var current = RoofCamera.perspective
    var target = RoofCamera.perspective
    var orbit = false
    var lastFrame: Date?
    /// Eases toward the target (0.12 per 60 Hz frame); orbit turns slowly. Returns true while moving.
    @discardableResult
    func step(_ now: Date, instant: Bool) -> Bool {
        let dt = min(0.1, now.timeIntervalSince(lastFrame ?? now)); lastFrame = now
        if orbit && !instant { target.yaw += dt * 0.12 }
        if instant { current = target; return false }
        let a = 1 - pow(1 - 0.12, dt * 60)
        current.yaw += (target.yaw - current.yaw) * a
        current.pitch += (target.pitch - current.pitch) * a
        current.zoom += (target.zoom - current.zoom) * a
        return abs(target.yaw - current.yaw) + abs(target.pitch - current.pitch) + abs(target.zoom - current.zoom) > 0.001 || orbit
    }
}

// MARK: - Geometry from the layout

struct RoofGeometry {
    struct Panel {
        var serial: String
        var array: String
        var facing: PanelOrientation.Facing
        var corners: [V3]       // c0→c1 along the long side
        var center: V3
        var tip: V3             // end of the 1.1 m normal
        var cellLines: [(V3, V3)]
    }
    /// A wall box (sub-panel, PVS6, AC disconnect, main panel).
    struct Box {
        var kind: String
        var center: V3          // x, y on the wall face; z mid-height
        var zLow: Double, zHigh: Double
        var halfAlong: Double, halfOut: Double
        var alongY: Bool        // wall runs north–south
        var wall: String?
        /// Ratings for the callout, in the UI language.
        var note: [String] = []
        /// A conduit drops from the eave into the box's top (drawn as a plain line, no current).
        var roofDrop = false
        var faces: [[V3]] {
            func v(_ a: Double, _ o: Double, _ z: Double) -> V3 {
                alongY ? V3(x: center.x + o, y: center.y + a, z: z) : V3(x: center.x + a, y: center.y + o, z: z)
            }
            let A = halfAlong, O = halfOut, lo = zLow, hi = zHigh
            return [
                [v(-A, -O, lo), v(A, -O, lo), v(A, -O, hi), v(-A, -O, hi)],
                [v(-A, O, lo), v(A, O, lo), v(A, O, hi), v(-A, O, hi)],
                [v(-A, -O, lo), v(-A, O, lo), v(-A, O, hi), v(-A, -O, hi)],
                [v(A, -O, lo), v(A, O, lo), v(A, O, hi), v(A, -O, hi)],
                [v(-A, -O, hi), v(A, -O, hi), v(A, O, hi), v(-A, O, hi)],
            ]
        }
        func at(_ z: Double) -> V3 { V3(x: center.x, y: center.y, z: z) }
    }
    /// A string's wiring: vertices in current order; `adds[i]` is the panel whose output joins at
    /// vertex i (nil for conduit points), so a segment carries everything added before its end.
    struct Circuit {
        var name: String
        var arrays: [String]
        var serials: [String]
        var vertices: [V3]
        var adds: [String?]
        var inferred: Bool
    }
    var panels: [Panel] = []
    var outline: [V3] = []      // at the eave height
    var eave: Double = 2.8
    var ridges: [(V3, V3)] = []
    var boxes: [Box] = []
    var junctionBox: V3?
    var circuits: [Circuit] = []
    /// Junction box → wall → sub-panel → AC disconnect → main panel → ground → out to the house / grid.
    var trunk: [V3] = []
    var arrayCenters: [String: V3] = [:]
    var arrayFacing: [String: PanelOrientation.Facing] = [:]
    var acVolts: Double = 240

    var pvs6: Box? { boxes.first { $0.kind == "pvs6" } }
    func box(_ kind: String) -> Box? { boxes.first { $0.kind == kind } }

    init() {}

    /// `azimuthOffset`: the house's measured rotation (degrees clockwise). The layout is drawn with
    /// cardinal arrays; the whole roof turns about its origin so the compass and the sun stay true.
    init(layout: RoofLayout, orientations: [PanelOrientation], azimuthOffset: Double = 0) {
        let rad = azimuthOffset * .pi / 180, (cs, sn) = (cos(rad), sin(rad))
        // Clockwise on the map: north (0, 1) → (sin δ, cos δ).
        func R(_ v: V3) -> V3 { V3(x: v.x * cs + v.y * sn, y: -v.x * sn + v.y * cs, z: v.z) }
        eave = layout.eaveHeight
        acVolts = layout.acVolts ?? 240
        outline = layout.outline.map { let w = layout.world($0); return R(V3(x: w.x, y: w.y, z: layout.eaveHeight)) }
        ridges = layout.ridges.map {
            let a = layout.world($0.from), b = layout.world($0.to)
            return (R(V3(x: a.x, y: a.y, z: layout.ridgeHeight)), R(V3(x: b.x, y: b.y, z: layout.ridgeHeight)))
        }
        for e in layout.equipment ?? [] {
            let w = layout.world(e.at)
            let alongY = e.wall.map { $0 == "west" || $0 == "east" } ?? true
            // Boxes move with the wall; their faces stay square to the axes (a few degrees at most).
            boxes.append(Box(kind: e.kind, center: R(V3(x: w.x + (e.dx ?? 0), y: w.y + (e.dy ?? 0), z: (e.zLow + e.zHigh) / 2)),
                             zLow: e.zLow, zHigh: e.zHigh, halfAlong: e.halfWidth ?? 0.3, halfOut: e.halfDepth ?? 0.1,
                             alongY: alongY, wall: e.wall,
                             note: RoofLayout.noteLines(e.note, language: Bundle.module.preferredLocalizations.first ?? "zh-Hans"),
                             roofDrop: e.conduitFromRoof ?? false))
        }
        if let j = layout.junctionBox { let w = layout.world(j.at); junctionBox = R(V3(x: w.x, y: w.y, z: j.z)) }
        let tanT = tan(layout.tilt * .pi / 180), sinT = sin(layout.tilt * .pi / 180), cosT = cos(layout.tilt * .pi / 180)
        let bySlot = Dictionary(orientations.map { ("\($0.array)#\($0.slot)", $0.serial) }, uniquingKeysWith: { a, _ in a })
        for arr in layout.arrays {
            guard let facing = PanelOrientation.Facing(azimuth: arr.azimuth) else { continue }
            arrayFacing[arr.group] = facing
            let az = arr.azimuth * .pi / 180
            let f = (x: sin(az), y: cos(az))                  // direction the panels face
            let eastWest = facing == .east || facing == .west // long side along x
            let hx = (eastWest ? layout.panelLength : layout.panelWidth) / 2
            let hy = (eastWest ? layout.panelWidth : layout.panelLength) / 2
            let centers = arr.slots.map { layout.world($0) }
            // Height rises along the up-slope direction (−facing) from the array's lowest edge.
            func d(_ x: Double, _ y: Double) -> Double { -(x * f.x + y * f.y) }
            let dmin = centers.flatMap { c in [d(c.x - hx, c.y - hy), d(c.x + hx, c.y - hy), d(c.x - hx, c.y + hy), d(c.x + hx, c.y + hy)] }.min() ?? 0
            func z(_ x: Double, _ y: Double) -> Double { layout.panelBaseHeight + (d(x, y) - dmin) * tanT }
            var sum = V3(x: 0, y: 0, z: 0)
            for (i, c) in centers.enumerated() {
                let xy: [(Double, Double)] = eastWest
                    ? [(c.x - hx, c.y - hy), (c.x + hx, c.y - hy), (c.x + hx, c.y + hy), (c.x - hx, c.y + hy)]
                    : [(c.x - hx, c.y - hy), (c.x - hx, c.y + hy), (c.x + hx, c.y + hy), (c.x + hx, c.y - hy)]
                let corners = xy.map { V3(x: $0.0, y: $0.1, z: z($0.0, $0.1)) }
                let center = V3(x: c.x, y: c.y, z: z(c.x, c.y))
                sum = sum + center
                var cells: [(V3, V3)] = []
                for k in 1..<6 { let t = Double(k) / 6; cells.append((corners[0].lerp(corners[1], t), corners[3].lerp(corners[2], t))) }
                for k in 1..<4 { let t = Double(k) / 4; cells.append((corners[0].lerp(corners[3], t), corners[1].lerp(corners[2], t))) }
                let n = V3(x: sinT * f.x, y: sinT * f.y, z: cosT)
                if let serial = bySlot["\(arr.group)#\(i)"] {
                    panels.append(Panel(serial: serial, array: arr.group, facing: facing, corners: corners.map(R), center: R(center),
                                        tip: R(center + n * 1.1), cellLines: cells.map { (R($0.0), R($0.1)) }))
                }
            }
            if !centers.isEmpty { arrayCenters[arr.group] = R(sum * (1 / Double(centers.count))) }
        }
        buildCircuits(layout, R)
        buildTrunk(layout.trunkLevels)
    }

    static func dist(_ a: V3, _ b: V3) -> Double { hypot(a.x - b.x, a.y - b.y) }

    /// Each string: inside an array, start at the panel nearest the incoming conduit (or, for the
    /// first array, the one farthest from where the string leaves), then nearest neighbour; arrays
    /// are joined by the roof conduits, and the string ends in the junction box.
    private mutating func buildCircuits(_ layout: RoofLayout, _ R: (V3) -> V3) {
        let cz = layout.conduitHeight ?? (layout.panelBaseHeight + 0.15)
        for c in layout.circuits ?? [] {
            let members = panels.filter { p in c.panels.map { $0.contains(p.serial) } ?? c.arrays.contains(p.array) }
            var verts: [V3] = [], adds: [String?] = []
            var entry: V3?
            for (i, arr) in c.arrays.enumerated() {
                let conduit = (c.conduits[safe: i] ?? []).map { let w = layout.world($0); return R(V3(x: w.x, y: w.y, z: cz)) }
                var rest = members.filter { $0.array == arr }
                let exit = conduit.first ?? (i == c.arrays.count - 1 ? junctionBox : nil)
                    ?? c.arrays[safe: i + 1].flatMap { arrayCenters[$0] }
                if let first = (entry.map { e in rest.min { Self.dist($0.center, e) < Self.dist($1.center, e) } }
                                ?? exit.map { x in rest.max { Self.dist($0.center, x) < Self.dist($1.center, x) } } ?? rest.first) {
                    var cur = first
                    rest.removeAll { $0.serial == first.serial }
                    verts.append(cur.center + V3(x: 0, y: 0, z: 0.06)); adds.append(cur.serial)
                    while let next = rest.min(by: { Self.dist($0.center, cur.center) < Self.dist($1.center, cur.center) }) {
                        rest.removeAll { $0.serial == next.serial }
                        verts.append(next.center + V3(x: 0, y: 0, z: 0.06)); adds.append(next.serial); cur = next
                    }
                }
                for q in conduit { verts.append(q); adds.append(nil) }
                entry = verts.last
            }
            if let j = junctionBox { verts.append(j); adds.append(nil) }
            circuits.append(Circuit(name: c.name, arrays: c.arrays, serials: members.map(\.serial), vertices: verts, adds: adds,
                                    inferred: c.inferred ?? true))
        }
    }

    /// Junction box → wall → along the eave to above the sub-panel → down into its top and out of its bottom → along the wall at the
    /// first level to under the disconnect, into its bottom → back down to the next level and along to
    /// under the main panel, into its bottom → out and down to the ground, away from the house.
    private mutating func buildTrunk(_ levels: [Double]?) {
        guard let j = junctionBox else { return }
        let chain = ["subPanel", "acDisconnect", "mainPanel"].compactMap { box($0) }
        guard let first = chain.first else { return }
        trunk = [j, V3(x: first.center.x, y: j.y, z: eave), first.at(eave), first.at(first.zHigh), first.at(first.zLow)]
        for i in 1..<chain.count {
            let a = chain[i - 1], b = chain[i]
            let level = levels?[safe: i - 1] ?? (min(a.zLow, b.zLow) - 0.2)
            trunk += [a.at(level), b.at(level), b.at(b.zLow)]
        }
        let last = chain.last!
        let out: V3 = last.alongY ? V3(x: last.wall == "east" ? 1 : -1, y: 0, z: 0) : V3(x: 0, y: last.wall == "north" ? 1 : -1, z: 0)
        trunk += [last.at(0) + out * 0.6, last.at(0) + out * 2.6]
    }
}

// MARK: - Palette

struct HoloPalette {
    var dark: Bool
    func hex(_ v: UInt32, _ a: Double = 1) -> Color {
        Color(red: Double((v >> 16) & 0xFF) / 255, green: Double((v >> 8) & 0xFF) / 255, blue: Double(v & 0xFF) / 255).opacity(a)
    }
    var cyan: Color { dark ? hex(0x4FE3FF) : hex(0x0A86A8) }
    var cyanBright: Color { dark ? hex(0x8AF3FF) : hex(0x066A86) }
    var gold: Color { dark ? hex(0xF5B841) : hex(0xC27F06) }
    var goldBright: Color { dark ? hex(0xFFE08A) : hex(0xE09A12) }
    var purple: Color { dark ? hex(0xA084FF) : hex(0x6B4FD6) }
    var green: Color { dark ? hex(0x35D99A) : hex(0x0E9F68) }
    var red: Color { dark ? hex(0xFF5D5D) : hex(0xD53A3A) }
    var orange: Color { dark ? hex(0xFF7A59) : hex(0xE0552F) }
    var north: Color { hex(0xFF7A59) }
    var text: Color { dark ? hex(0xD8F6FF) : hex(0x10324A) }
    var faint: Color { dark ? hex(0x4FE3FF, 0.16) : hex(0x0A86A8, 0.22) }
    var background: [Color] { dark ? [hex(0x0B1424), hex(0x05070C)] : [hex(0xF3F8FD), hex(0xDCE8F3)] }

    /// 0…nameplate W: #1c3358 → #4fe3ff → #f5b841.
    func power(_ f: Double) -> Color {
        let stops: [(Double, UInt32)] = [(0, dark ? 0x1C3358 : 0x9DB3D3), (0.5, dark ? 0x4FE3FF : 0x1BA9CC), (1, dark ? 0xF5B841 : 0xD98E0B)]
        let f = max(0, min(1, f))
        let i = f < 0.5 ? 0 : 1
        let t = (f - stops[i].0) / (stops[i + 1].0 - stops[i].0)
        func ch(_ v: UInt32, _ s: UInt32) -> Double { Double((v >> s) & 0xFF) / 255 }
        let a = stops[i].1, b = stops[i + 1].1
        return Color(red: ch(a, 16) + (ch(b, 16) - ch(a, 16)) * t, green: ch(a, 8) + (ch(b, 8) - ch(a, 8)) * t,
                     blue: ch(a, 0) + (ch(b, 0) - ch(a, 0)) * t)
    }
    func confidence(_ p: Double, confirmed: Bool) -> Color {
        confirmed ? cyan : p >= 0.9 ? green : p >= 0.7 ? gold : orange
    }
    func facing(_ f: PanelOrientation.Facing) -> Color {
        switch f { case .south: gold; case .west: cyan; case .east: purple; case .north: green }
    }
}

extension PanelOrientation.Facing {
    var title: String {
        switch self { case .south: L("roof.facing.south"); case .west: L("roof.facing.west"); case .east: L("roof.facing.east"); case .north: L("roof.facing.north") }
    }
}

// MARK: - Frame data

enum RoofColorMode: String, CaseIterable, Identifiable { case power, energy, confidence
    var id: String { rawValue }
    var title: String { LD("roof.mode." + rawValue) }
    var icon: String {
        switch self { case .power: "bolt.fill"; case .energy: "sun.max.fill"; case .confidence: "checkmark.seal" }
    }
}

/// What a frame shows: per-panel power and energy at the displayed time.
struct RoofFrame {
    var time: Date
    var isLive: Bool
    var kW: [String: Double] = [:]
    var kWh: [String: Double] = [:]
    var arrayKW: [String: Double] = [:]
    var totalKW: Double = 0
    var sun: (elevation: Double, azimuth: Double) = (0, 0)
    var night: Bool { sun.elevation < 0 }
    var gatewayOnline = false
    /// Heat-sink temperature per panel (°C) at the displayed time; a missing key is "no data".
    var tempC: [String: Double] = [:]
    var thermal = ThermalScale(lo: 0, hi: 12)
    /// Panels at least the hot-spot threshold above the median temperature at this moment.
    var hotspots: [String: Double] = [:]   // serial → °C above its facing's median
    /// Facings with too few readings to judge.
    var unjudged: [PanelOrientation.Facing] = []
    /// The moon from the site at the displayed time, its phase, and an eclipse in progress.
    var moon: Moon.Position?
    var moonPhase: Moon.Phase?
    var eclipse: Moon.Eclipse?
}

/// Iron colour ramp for the thermal view, over a range fitted to the current temperatures.
struct ThermalScale: Equatable {
    var lo: Double, hi: Double

    /// Min − 1 °C … max + 1 °C, at least 12 °C wide (centred).
    static func fit(_ temps: [Double]) -> ThermalScale {
        guard let mn = temps.min(), let mx = temps.max() else { return ThermalScale(lo: 0, hi: 12) }
        var lo = mn - 1, hi = mx + 1
        if hi - lo < 12 { let mid = (lo + hi) / 2; lo = mid - 6; hi = mid + 6 }
        return ThermalScale(lo: lo, hi: hi)
    }

    func fraction(_ c: Double) -> Double { max(0, min(1, (c - lo) / max(0.1, hi - lo))) }

    static let stops: [(Double, UInt32)] = [(0, 0x1B0C41), (0.2, 0x4A0C6B), (0.45, 0xA52C60), (0.7, 0xED6925), (0.88, 0xFBB61A), (1, 0xFCFFA4)]

    static func color(_ f: Double) -> Color {
        let f = max(0, min(1, f))
        let i = max(0, (stops.lastIndex { $0.0 <= f } ?? 0))
        let j = min(stops.count - 1, i + 1)
        let t = j == i ? 0 : (f - stops[i].0) / (stops[j].0 - stops[i].0)
        func ch(_ v: UInt32, _ s: UInt32) -> Double { Double((v >> s) & 0xFF) / 255 }
        let a = stops[i].1, b = stops[j].1
        return Color(red: ch(a, 16) + (ch(b, 16) - ch(a, 16)) * t, green: ch(a, 8) + (ch(b, 8) - ch(a, 8)) * t,
                     blue: ch(a, 0) + (ch(b, 0) - ch(a, 0)) * t)
    }
}

// MARK: - Renderer

struct RoofRenderer {
    var geo: RoofGeometry
    var cam: RoofCamera
    var size: CGSize
    var pal: HoloPalette
    var frame: RoofFrame
    var mode: RoofColorMode
    var orientations: [String: PanelOrientation]
    var labels: [String: String]
    var confidence: (PanelOrientation) -> Double
    var selected: String?
    var sunTrack: [V3]
    /// Today's moon path (pieces above the horizon) and whether the moon layer is on.
    var moonTrack: [[V3]] = []
    var showMoon = false
    var t: Double              // animation clock (seconds)
    var motion: Bool           // false with Reduce Motion
    /// Thermal view: panels coloured by heat-sink temperature (overrides the colour mode).
    var thermal = false
    /// `.all` while the camera moves; when idle the scene is split into a still `.base` layer
    /// (redrawn only when data changes) and a light `.dynamic` overlay (flow, scan ring, light).
    /// `.boxLabel(i)`: only wall box i's text card (an overlay that fades in on hover).
    enum Layer: Equatable { case all, base, dynamic, boxLabel(Int) }
    var layer: Layer = .all
    /// Wall boxes' text cards in the scene (`设备说明` on); off, they show one at a time on hover
    /// (`Layer.boxLabel`). The boxes, the junction box and the cable route always draw.
    var boxLabels = true
    /// With `boxLabels` off, the hovered box whose card draws in the `.all` layer (while the camera
    /// moves the scene redraws every frame, so the card is drawn with it instead of as an overlay).
    var hoverBox: Int?

    static let R = 10.5
    /// Space taken by the overlay plates (time at top-left, legend at bottom-left), incl. their inset.
    static let infoPlate = CGSize(width: 290, height: 48)
    static let legendPlate = CGSize(width: 350, height: 100)
    /// Per-panel nameplate (kW) for the power colours and flow speeds: Settings › panel nameplate.
    var nameplateKW = AppModel.defaultNameplateW / 1000

    func p(_ v: V3) -> CGPoint { cam.pt(v, size) }

    func polyline(_ pts: [V3], closed: Bool = false) -> Path {
        var path = Path()
        guard let f = pts.first else { return path }
        path.move(to: p(f))
        for q in pts.dropFirst() { path.addLine(to: p(q)) }
        if closed { path.closeSubpath() }
        return path
    }

    func circle(_ r: Double, z: Double = 0, steps: Int = 96) -> Path {
        polyline((0...steps).map { i in let a = Double(i) / Double(steps) * 2 * .pi; return V3(x: r * sin(a), y: r * cos(a), z: z) })
    }

    func draw(_ ctx: inout GraphicsContext) {
        if case .boxLabel(let i) = layer {
            for it in boxLabelLayout() where it.index == i { drawBoxLabel(&ctx, it) }
            return
        }
        if layer == .dynamic {
            drawScanRing(&ctx)
            drawSunGlow(&ctx)
            drawCurrents(&ctx)
            if let pvs = geo.pvs6 { drawStatusLight(&ctx, pvs) }
            return
        }
        drawCompass(&ctx)
        drawHouseBase(&ctx)
        drawSun(&ctx)
        drawMoon(&ctx)
        if thermal { drawHeatHalos(&ctx) }
        // Painter's algorithm: panels and wall boxes from far to near.
        var items: [(Double, Int)] = geo.panels.indices.map { (cam.project(geo.panels[$0].center, size).1, $0) }
        for (i, b) in geo.boxes.enumerated() { items.append((cam.project(b.center, size).1, -1 - i)) }
        for (_, i) in items.sorted(by: { $0.0 > $1.0 }) {
            if i < 0 { drawBox(&ctx, geo.boxes[-1 - i]) } else { drawPanel(&ctx, geo.panels[i]) }
        }
        drawRidges(&ctx)
        drawCurrents(&ctx)
        drawRoofDrops(&ctx)
        drawMonitorLinks(&ctx)
        drawSelectionLinks(&ctx)
        drawBoxLabels(&ctx)
    }

    // Ground compass, grid rings and the scan ring.
    func drawCompass(_ ctx: inout GraphicsContext) {
        let R = Self.R
        var r = 3.0
        while r < R { ctx.stroke(circle(r), with: .color(pal.faint), lineWidth: 0.6); r += 2.5 }
        ctx.stroke(circle(R), with: .color(pal.cyan.opacity(0.5)), lineWidth: 1.2)
        for deg in stride(from: 0, to: 360, by: 5) {
            let a = Double(deg) * .pi / 180
            let major = deg % 30 == 0, cardinal = deg % 90 == 0
            let inner = R - (cardinal ? 0.9 : major ? 0.6 : 0.3)
            var path = Path()
            path.move(to: p(V3(x: inner * sin(a), y: inner * cos(a), z: 0)))
            path.addLine(to: p(V3(x: R * sin(a), y: R * cos(a), z: 0)))
            ctx.stroke(path, with: .color(pal.cyan.opacity(major ? 0.75 : 0.35)), lineWidth: major ? 1.2 : 0.6)
            if major {
                let at = p(V3(x: (R + 2) * sin(a), y: (R + 2) * cos(a), z: 0))
                let text: String, color: Color
                switch deg {
                case 0: (text, color) = ("N", pal.north)
                case 90: (text, color) = ("E", pal.cyanBright)
                case 180: (text, color) = ("S", pal.cyanBright)
                case 270: (text, color) = ("W", pal.cyanBright)
                default: (text, color) = ("\(deg)°", pal.cyan.opacity(0.6))
                }
                ctx.draw(Text(text).font(.system(size: cardinal ? 13 : 9, weight: cardinal ? .bold : .regular, design: .monospaced))
                    .foregroundColor(color), at: at)
            }
        }
        if layer == .all { drawScanRing(&ctx) }
    }

    func drawScanRing(_ ctx: inout GraphicsContext) {
        let R = Self.R
        if motion {
            let f = (t / 4).truncatingRemainder(dividingBy: 1)
            ctx.stroke(circle(R * f), with: .color(pal.cyan.opacity(0.45 * (1 - f))), lineWidth: 1.4)
        }
    }

    func drawHouseBase(_ ctx: inout GraphicsContext) {
        guard !geo.outline.isEmpty else { return }
        let ground = geo.outline.map { V3(x: $0.x, y: $0.y, z: 0) }
        ctx.fill(polyline(ground, closed: true), with: .color(pal.cyan.opacity(pal.dark ? 0.06 : 0.08)))
        ctx.stroke(polyline(ground, closed: true), with: .color(pal.cyan.opacity(0.35)), lineWidth: 0.8)
        for (g, e) in zip(ground, geo.outline) {
            var path = Path(); path.move(to: p(g)); path.addLine(to: p(e))
            ctx.stroke(path, with: .color(pal.cyan.opacity(0.28)), lineWidth: 0.8)
        }
        ctx.stroke(polyline(geo.outline, closed: true), with: .color(pal.cyan.opacity(0.7)), lineWidth: 1.3)
    }

    func drawRidges(_ ctx: inout GraphicsContext) {
        for (a, b) in geo.ridges {
            var path = Path(); path.move(to: p(a)); path.addLine(to: p(b))
            ctx.stroke(path, with: .color(pal.cyan.opacity(0.55)), style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
        }
    }

    func drawSun(_ ctx: inout GraphicsContext) {
        if sunTrack.count > 1 {
            ctx.stroke(polyline(sunTrack), with: .color(pal.gold.opacity(0.55)), style: StrokeStyle(lineWidth: 1, dash: [3, 5]))
        }
        let el = frame.sun.elevation * .pi / 180, az = frame.sun.azimuth * .pi / 180
        // At night the moon (drawMoon) takes over.
        if frame.night { return }
        let s = V3(x: 13 * cos(el) * sin(az), y: 13 * cos(el) * cos(az), z: 13 * sin(el))
        let c = p(s)
        // Ground line from the centre toward the sun's azimuth.
        var g = Path(); g.move(to: p(V3(x: 0, y: 0, z: 0))); g.addLine(to: p(V3(x: Self.R * sin(az), y: Self.R * cos(az), z: 0)))
        ctx.stroke(g, with: .color(pal.gold.opacity(0.9)), lineWidth: 1.6)
        // A few faint rays toward the roof.
        for target in geo.arrayCenters.values.prefix(5) {
            var ray = Path(); ray.move(to: c); ray.addLine(to: p(target))
            ctx.stroke(ray, with: .color(pal.goldBright.opacity(0.12)), lineWidth: 1)
        }
        // The halo breathes in the dynamic layer; still (drawn here) when idle layers are merged.
        if layer == .all { drawSunGlow(&ctx) }
        ctx.fill(Path(ellipseIn: CGRect(x: c.x - 10, y: c.y - 10, width: 20, height: 20)), with: .color(pal.goldBright.opacity(0.9)))
    }

    func sunPoint() -> CGPoint? {
        guard !frame.night else { return nil }
        let el = frame.sun.elevation * .pi / 180, az = frame.sun.azimuth * .pi / 180
        return p(V3(x: 13 * cos(el) * sin(az), y: 13 * cos(el) * cos(az), z: 13 * sin(el)))
    }

    func drawSunGlow(_ ctx: inout GraphicsContext) {
        guard let c = sunPoint() else { return }
        let k = motion ? 1 + 0.08 * sin(t * 2 * .pi / 3) : 1 // slow 3 s breath
        for (r, a) in [(26.0, 0.10), (17.0, 0.18)] {
            let rr = r * k
            ctx.fill(Path(ellipseIn: CGRect(x: c.x - rr, y: c.y - rr, width: 2 * rr, height: 2 * rr)), with: .color(pal.gold.opacity(a)))
        }
    }

    /// Soft radial glow under each panel, larger and brighter the hotter it is (additive in dark mode).
    func drawHeatHalos(_ ctx: inout GraphicsContext) {
        let s = min(size.width, size.height) / 21 * cam.zoom
        ctx.drawLayer { l in
            if pal.dark { l.blendMode = .plusLighter }
            for panel in geo.panels {
                guard let c = frame.tempC[panel.serial] else { continue }
                let f = frame.thermal.fraction(c)
                let r = s * (0.9 + 1.6 * f)
                let at = p(panel.center)
                let col = ThermalScale.color(f)
                let a = (pal.dark ? 0.16 : 0.10) + (pal.dark ? 0.34 : 0.22) * f
                l.fill(Path(ellipseIn: CGRect(x: at.x - r, y: at.y - r * 0.8, width: 2 * r, height: 1.6 * r)),
                       with: .radialGradient(Gradient(colors: [col.opacity(a), col.opacity(0)]), center: at, startRadius: 0, endRadius: r))
            }
        }
    }

    func value(_ serial: String, _ o: PanelOrientation?) -> (Color, String) {
        if thermal {
            guard let c = frame.tempC[serial] else { return (pal.text.opacity(0.35), L("roof.thermal.noData")) }
            return (ThermalScale.color(frame.thermal.fraction(c)), "\(Int(c.rounded()))°C")
        }
        switch mode {
        case .power:
            let kw = frame.kW[serial] ?? 0
            return (pal.power(kw / nameplateKW), frame.night ? L("roof.sleeping") : "\(Int((kw * 1000).rounded())) W")
        case .energy:
            let mx = max(0.01, frame.kWh.values.max() ?? 0)
            let e = frame.kWh[serial] ?? 0
            return (pal.power(e / mx), e.fixed(2))
        case .confidence:
            guard let o else { return (pal.orange, "—") }
            let c = confidence(o)
            return (pal.confidence(c, confirmed: o.confirmed), o.confirmed ? "✓" : "\(Int((c * 100).rounded()))%")
        }
    }

    func drawPanel(_ ctx: inout GraphicsContext, _ panel: RoofGeometry.Panel) {
        let o = orientations[panel.serial]
        let (color, text) = value(panel.serial, o)
        let quad = polyline(panel.corners, closed: true)
        let a = p(panel.corners[0]), b = p(panel.corners[2])
        let temp = thermal ? frame.tempC[panel.serial] : nil
        let heat = temp.map { frame.thermal.fraction($0) }
        if thermal && temp == nil {
            // No reading: grey diagonal hatching.
            ctx.fill(quad, with: .color(pal.text.opacity(0.08)))
            var hatch = Path()
            let box = quad.boundingRect
            var x = box.minX - box.height
            while x < box.maxX { hatch.move(to: CGPoint(x: x, y: box.maxY)); hatch.addLine(to: CGPoint(x: x + box.height, y: box.minY)); x += 5 }
            var c = ctx; c.clip(to: quad)
            c.stroke(hatch, with: .color(pal.text.opacity(0.28)), lineWidth: 0.7)
        } else if let heat {
            // Opacity rises with the temperature.
            ctx.fill(quad, with: .linearGradient(Gradient(colors: [color.opacity(0.45 + 0.5 * heat), color.opacity(0.22 + 0.45 * heat)]),
                                                 startPoint: a, endPoint: b))
        } else {
            ctx.fill(quad, with: .linearGradient(Gradient(colors: [color.opacity(pal.dark ? 0.62 : 0.7), color.opacity(pal.dark ? 0.22 : 0.35)]),
                                                 startPoint: a, endPoint: b))
        }
        var cells = Path()
        for (u, v) in panel.cellLines { cells.move(to: p(u)); cells.addLine(to: p(v)) }
        ctx.stroke(cells, with: .color(pal.cyan.opacity(0.18)), lineWidth: 0.5)
        let unsure = o.map { !$0.confirmed && confidence($0) < 0.9 } ?? true
        let isSel = panel.serial == selected
        ctx.stroke(quad, with: .color(color.opacity(0.35)), lineWidth: 4) // glow
        ctx.stroke(quad, with: .color(isSel ? Color.white : color),
                   style: StrokeStyle(lineWidth: isSel ? 2.6 : 1.1, dash: unsure && !isSel ? [4, 3] : []))
        // Normal: where the panel faces.
        var n = Path(); n.move(to: p(panel.center)); n.addLine(to: p(panel.tip))
        ctx.stroke(n, with: .color(pal.cyanBright.opacity(0.7)), lineWidth: 1)
        let tp = p(panel.tip)
        ctx.fill(Path(ellipseIn: CGRect(x: tp.x - 2, y: tp.y - 2, width: 4, height: 4)), with: .color(pal.cyanBright))
        let c = p(panel.center)
        let fs = max(7, min(11, 8.5 * cam.zoom))
        // On bright heat colours the label turns dark.
        let ink = (heat ?? 0) > 0.72 ? Color(red: 0.12, green: 0.05, blue: 0.2) : pal.text
        ctx.draw(Text(labels[panel.serial] ?? String(panel.serial.suffix(4))).font(.system(size: fs, weight: .bold, design: .monospaced))
            .foregroundColor(ink), at: CGPoint(x: c.x, y: c.y - fs * 0.55))
        ctx.draw(Text(text).font(.system(size: fs - 1, weight: thermal ? .semibold : .regular, design: .monospaced)).foregroundColor(ink.opacity(0.85)),
                 at: CGPoint(x: c.x, y: c.y + fs * 0.6))
        // Hot spot: red outline (it pulses in the animation layer; still here when that is off).
        if thermal, frame.hotspots[panel.serial] != nil, layer == .all || !motion {
            ctx.stroke(quad, with: .color(pal.red.opacity(0.9)), lineWidth: 2.4)
        }
    }

    func drawBox(_ ctx: inout GraphicsContext, _ box: RoofGeometry.Box) {
        let isPVS = box.kind == "pvs6"
        let col = isPVS ? pal.purple : pal.goldBright
        for f in box.faces.sorted(by: { cam.project($0[0].lerp($0[2], 0.5), size).1 > cam.project($1[0].lerp($1[2], 0.5), size).1 }) {
            let path = polyline(f, closed: true)
            ctx.fill(path, with: .color(col.opacity(isPVS ? 0.22 : 0.08)))
            ctx.stroke(path, with: .color(col.opacity(isPVS ? 0.9 : 0.6)), lineWidth: 1)
        }
        if isPVS && (layer == .all || !motion) { drawStatusLight(&ctx, box) }
    }

    func drawStatusLight(_ ctx: inout GraphicsContext, _ box: RoofGeometry.Box) {
        // Status light: online blinks green once a second, offline is red.
        let on = !frame.isLive || frame.gatewayOnline
        let lit = !motion || !on || (t.truncatingRemainder(dividingBy: 1) < 0.55)
        let face = box.alongY ? V3(x: box.center.x - box.halfOut - 0.01, y: box.center.y, z: box.zHigh - 0.15)
                              : V3(x: box.center.x, y: box.center.y - box.halfOut - 0.01, z: box.zHigh - 0.15)
        let led = p(face)
        let c = on ? pal.green : pal.red
        if lit {
            ctx.fill(Path(ellipseIn: CGRect(x: led.x - 6, y: led.y - 6, width: 12, height: 12)), with: .color(c.opacity(0.25)))
            ctx.fill(Path(ellipseIn: CGRect(x: led.x - 2.5, y: led.y - 2.5, width: 5, height: 5)), with: .color(c))
        } else {
            ctx.fill(Path(ellipseIn: CGRect(x: led.x - 2, y: led.y - 2, width: 4, height: 4)), with: .color(c.opacity(0.35)))
        }
    }

    /// Outward direction from the wall (west wall → −x).
    func outward(_ b: RoofGeometry.Box) -> V3 {
        switch b.wall { case "east": V3(x: 1, y: 0, z: 0); case "north": V3(x: 0, y: 1, z: 0); case "south": V3(x: 0, y: -1, z: 0)
        default: V3(x: -1, y: 0, z: 0) }
    }

    /// One wall box's text card: lines (plain text, so they can be measured without a context),
    /// the leader's anchor on the box and the card's place in the column.
    struct BoxLabel {
        struct Line { var text: String; var size: CGFloat; var weight: Font.Weight = .regular; var mono = false; var color: Color }
        var index: Int
        var anchor: CGPoint
        var lines: [Line]
        var color: Color
        var rect: CGRect
    }

    static func width(_ l: BoxLabel.Line) -> CGFloat {
        let w: NSFont.Weight = l.weight == .semibold ? .semibold : l.weight == .medium ? .medium : .regular
        let font = l.mono ? NSFont.monospacedSystemFont(ofSize: l.size, weight: w) : NSFont.systemFont(ofSize: l.size, weight: w)
        return ceil((l.text as NSString).size(withAttributes: [.font: font]).width)
    }

    /// Wall box labels as a leader-line column to the left of the boxes (on screen): sorted by the
    /// anchors' screen y, stacked 5 pt apart, kept inside the canvas — they never overlap, at any angle.
    /// Every card keeps its place whether the others are shown or not.
    func boxLabelLayout() -> [BoxLabel] {
        var items: [BoxLabel] = geo.boxes.enumerated().map { i, b in
            let isPVS = b.kind == "pvs6"
            let lines: [BoxLabel.Line] = (isPVS
                ? [.init(text: L("roof.pvs6"), size: 10.5, weight: .semibold, color: pal.purple),
                   .init(text: String(format: L("roof.pvs6.monitor"), frame.totalKW.fixed(2)), size: 9, mono: true, color: pal.text.opacity(0.85))]
                : [.init(text: LD("roof.box." + b.kind), size: 9.5, weight: .medium, color: pal.goldBright)])
                + b.note.map { .init(text: $0, size: 8.5, mono: true, color: pal.text.opacity(0.75)) }
            let w = lines.map(Self.width).max() ?? 40
            return BoxLabel(index: i, anchor: p(b.center + outward(b) * b.halfOut), lines: lines, color: isPVS ? pal.purple : pal.goldBright,
                            rect: CGRect(x: 0, y: 0, width: w + 20, height: CGFloat(lines.count) * 12 + 6))
        }
        guard !items.isEmpty else { return [] }
        items.sort { $0.anchor.y < $1.anchor.y }
        let widest = items.map(\.rect.width).max() ?? 0
        let colRight = max(widest + 4, (items.map(\.anchor.x).min() ?? 0) - 38)
        // Keep the column on the canvas and clear of the overlays (time plate top-left, legend bottom-left).
        let colLeft = colRight - widest
        let top: CGFloat = colLeft < Self.infoPlate.width ? Self.infoPlate.height : 4
        let bottom: CGFloat = size.height - (colLeft < Self.legendPlate.width ? Self.legendPlate.height : 4)
        var ys: [CGFloat] = []
        var next: CGFloat = top
        for it in items {
            let y = max(next, it.anchor.y - it.rect.height / 2)
            ys.append(y); next = y + it.rect.height + 5
        }
        let overflow = (ys.last ?? 0) + (items.last?.rect.height ?? 0) - bottom
        if overflow > 0 { ys = ys.map { max(top, $0 - overflow) } }
        for k in items.indices {
            items[k].rect.origin = CGPoint(x: colRight - items[k].rect.width, y: ys[k])
        }
        return items
    }

    func drawBoxLabel(_ ctx: inout GraphicsContext, _ it: BoxLabel) {
        let rect = it.rect
        var lead = Path(); lead.move(to: CGPoint(x: rect.maxX, y: rect.midY)); lead.addLine(to: it.anchor)
        ctx.stroke(lead, with: .color(it.color.opacity(0.7)), lineWidth: 0.8)
        ctx.fill(Path(ellipseIn: CGRect(x: it.anchor.x - 2, y: it.anchor.y - 2, width: 4, height: 4)), with: .color(it.color))
        let plate = Path(roundedRect: rect, cornerRadius: 5)
        ctx.fill(plate, with: .color(pal.dark ? Color.black.opacity(0.45) : Color.white.opacity(0.7)))
        ctx.stroke(plate, with: .color(it.color.opacity(0.8)), lineWidth: 0.8)
        for (k, l) in it.lines.enumerated() {
            let font: Font = l.mono ? .system(size: l.size, weight: l.weight, design: .monospaced) : .system(size: l.size, weight: l.weight)
            ctx.draw(Text(l.text).font(font).foregroundColor(l.color), at: CGPoint(x: rect.midX, y: rect.minY + 9 + CGFloat(k) * 12))
        }
    }

    func drawBoxLabels(_ ctx: inout GraphicsContext) {
        drawJunctionBox(&ctx)
        let items = boxLabelLayout().filter { boxLabels || (layer == .all && $0.index == hoverBox) }
        for it in items { drawBoxLabel(&ctx, it) }
        drawTrunkLabel(&ctx, avoiding: items.map(\.rect))
    }

    /// The wall box under the pointer, for the hover cards: each box's screen outline grown by 12 pt;
    /// the one showing (`current`) also keeps the space out to its card, so moving onto the card does
    /// not hide it. The nearest box wins where grown outlines overlap.
    func boxHover(_ point: CGPoint, current: Int?) -> Int? {
        func outline(_ i: Int) -> CGRect {
            let pts = geo.boxes[i].faces.flatMap { $0 }.map(p)
            let xs = pts.map(\.x), ys = pts.map(\.y)
            return CGRect(x: xs.min() ?? 0, y: ys.min() ?? 0, width: (xs.max() ?? 0) - (xs.min() ?? 0),
                          height: (ys.max() ?? 0) - (ys.min() ?? 0)).insetBy(dx: -12, dy: -12)
        }
        if let c = current, geo.boxes.indices.contains(c), let card = boxLabelLayout().first(where: { $0.index == c }),
           outline(c).union(card.rect.insetBy(dx: -8, dy: -8)).contains(point) { return c }
        return geo.boxes.indices.filter { outline($0).contains(point) }
            .min { hypot(outline($0).midX - point.x, outline($0).midY - point.y) < hypot(outline($1).midX - point.x, outline($1).midY - point.y) }
    }

    /// "→ House / grid" at the end of the trunk, a little north; moved clear of the label column.
    func drawTrunkLabel(_ ctx: inout GraphicsContext, avoiding column: [CGRect]) {
        guard let last = geo.trunk.last else { return }
        let text = ctx.resolve(Text(L("roof.trunk.out")).font(.system(size: 9.5, weight: .semibold, design: .monospaced))
            .foregroundColor(pal.goldBright))
        let sz = text.measure(in: CGSize(width: 300, height: 30))
        let at = p(last + V3(x: 0, y: 1.2, z: 0))
        var rect = CGRect(x: at.x - sz.width, y: at.y - sz.height / 2, width: sz.width, height: sz.height)
        let legend = CGRect(x: 0, y: size.height - Self.legendPlate.height, width: Self.legendPlate.width, height: Self.legendPlate.height)
        if legend.intersects(rect) { rect.origin.y = legend.minY - sz.height - 4 }
        if let hit = column.first(where: { $0.insetBy(dx: -3, dy: -3).intersects(rect) }) {
            // Above the column if there is room, else below it.
            let top = (column.map(\.minY).min() ?? hit.minY) - sz.height - 4
            rect.origin.y = top >= 2 ? top : (column.map(\.maxY).max() ?? hit.maxY) + 4
            rect.origin.x = min(rect.origin.x, hit.maxX - sz.width)
        }
        ctx.draw(text, in: rect)
    }

    func drawJunctionBox(_ ctx: inout GraphicsContext) {
        if let j = geo.junctionBox {
            let c = p(j)
            ctx.fill(Path(CGRect(x: c.x - 4, y: c.y - 4, width: 8, height: 8)), with: .color(pal.goldBright.opacity(0.85)))
            ctx.draw(Text("J-Box").font(.system(size: 8.5, weight: .bold, design: .monospaced)).foregroundColor(pal.goldBright),
                     at: CGPoint(x: c.x, y: c.y - 10))
        }
    }

    /// Conduits that come down the wall from the roof into a box's top besides the trunk: plain
    /// lines, no current (what they carry is not in the drawings).
    func drawRoofDrops(_ ctx: inout GraphicsContext) {
        for b in geo.boxes where b.roofDrop {
            var path = Path(); path.move(to: p(b.at(geo.eave))); path.addLine(to: p(b.at(b.zHigh)))
            ctx.stroke(path, with: .color(pal.goldBright.opacity(0.45)), style: StrokeStyle(lineWidth: 2, lineCap: .round))
        }
    }

    /// PVS6 is not in the power path: it takes power (its 15 A breaker) and talks over a thin line
    /// from the sub-panel — solid — and reads the main panel's CTs — dashed. No current flows here.
    func drawMonitorLinks(_ ctx: inout GraphicsContext) {
        guard let pvs = geo.pvs6 else { return }
        for (kind, dash) in [("subPanel", [CGFloat]()), ("mainPanel", [3, 3])] {
            guard let b = geo.box(kind) else { continue }
            let o = outward(pvs) * (pvs.halfOut + 0.05)
            var path = Path(); path.move(to: p(pvs.center + o)); path.addLine(to: p(b.center + o))
            ctx.stroke(path, with: .color(pal.purple.opacity(0.85)), style: StrokeStyle(lineWidth: 1, dash: dash))
        }
    }

    /// Current lines: a translucent base line (static layer) with a dot-dash flowing toward the
    /// junction box on top (dynamic layer). A segment's width and brightness follow the power gathered
    /// before it; the speed is one per string (its total) and continuous, so it never locks to the
    /// frame rate. The phase is computed from the clock (not accumulated per frame) and reduced
    /// modulo the dash period, and the offset runs on along the screen length across joints.
    func drawCurrents(_ ctx: inout GraphicsContext) {
        let total = frame.totalKW
        let dash: [CGFloat] = [3, 9], period = 12.0
        // Light mode: deep amber base, bright gold dots with a thin dark edge for contrast.
        let baseColor = pal.dark ? pal.gold.opacity(0.22) : HoloPalette(dark: false).hex(0xB45309, 0.45)
        let dotColor = pal.dark ? pal.goldBright : HoloPalette(dark: false).hex(0xFFC83D)
        let edge = HoloPalette(dark: false).hex(0x4A2C00, 0.75)
        func flow(_ pts: [V3], cum: [Double], ratedKW: Double, speedFrac: Double, base: Double) {
            guard pts.count > 1 else { return }
            if layer != .dynamic {
                ctx.stroke(polyline(pts), with: .color(baseColor), lineWidth: base + 1)
            }
            guard !frame.night, speedFrac > 0.003 else { return }
            let speed = motion ? 17.3 + 61.7 * min(1, speedFrac) : 0 // px/s
            let phase0 = (t * speed).truncatingRemainder(dividingBy: period)
            var length = 0.0
            for i in 0..<(pts.count - 1) {
                let a = p(pts[i]), b = p(pts[i + 1])
                let f = min(1, max(0, cum[i] / max(0.05, ratedKW)))
                defer { length += hypot(b.x - a.x, b.y - a.y) }
                guard f > 0.002 else { continue }
                var seg = Path(); seg.move(to: a); seg.addLine(to: b)
                if layer != .dynamic && pal.dark {
                    ctx.stroke(seg, with: .color(pal.goldBright.opacity(0.08 + 0.25 * f)), style: StrokeStyle(lineWidth: base + 2 + 5 * f, lineCap: .round))
                }
                guard layer != .base else { continue }
                let w = base * (0.7 + 1.2 * f)
                let phase = CGFloat((length - phase0).truncatingRemainder(dividingBy: period) + period)
                if !pal.dark {
                    ctx.stroke(seg, with: .color(edge), style: StrokeStyle(lineWidth: w + 1.4, lineCap: .round, dash: dash, dashPhase: phase))
                }
                ctx.stroke(seg, with: .color(dotColor.opacity(0.55 + 0.45 * f)),
                           style: StrokeStyle(lineWidth: w, lineCap: .round, dash: dash, dashPhase: phase))
            }
        }
        for c in geo.circuits {
            var acc = 0.0
            let cum = c.adds.map { s -> Double in if let s { acc += frame.kW[s] ?? 0 }; return acc }
            let rated = Double(max(1, c.serials.count)) * nameplateKW
            flow(c.vertices, cum: cum, ratedKW: rated, speedFrac: acc / rated, base: 1.6)
        }
        let rated = max(0.3, Double(geo.panels.count) * nameplateKW)
        flow(geo.trunk, cum: Array(repeating: total, count: geo.trunk.count), ratedKW: rated, speedFrac: total / rated, base: 3)
    }

    /// The idle animation as Core Animation layers (see `RoofFlowLayer`): the same dot-dashes,
    /// scan ring, status light and sun halo the `.dynamic` canvas layer would draw.
    func flowScene() -> FlowScene {
        var scene = FlowScene()
        guard motion else { return scene }
        let ringPts = (0..<96).map { i -> CGPoint in
            let a = Double(i) / 96 * 2 * .pi
            return p(V3(x: Self.R * sin(a), y: Self.R * cos(a), z: 0))
        }
        let c = p(V3(x: 0, y: 0, z: 0))
        scene.ring = .init(center: c, points: ringPts.map { CGPoint(x: $0.x - c.x, y: $0.y - c.y) }, color: pal.cyan.opacity(0.45).cg)
        if let s = sunPoint() { scene.halo = .init(center: s, color: pal.gold.cg) }
        if let box = geo.pvs6 {
            let on = !frame.isLive || frame.gatewayOnline
            let face = box.alongY ? V3(x: box.center.x - box.halfOut - 0.01, y: box.center.y, z: box.zHigh - 0.15)
                                  : V3(x: box.center.x, y: box.center.y - box.halfOut - 0.01, z: box.zHigh - 0.15)
            scene.light = .init(point: p(face), color: (on ? pal.green : pal.red).cg, blinks: on)
        }
        if thermal {
            scene.hot = geo.panels.filter { frame.hotspots[$0.serial] != nil }.map { $0.corners.map(p) }
            scene.hotColor = pal.red.cg
        }
        guard !frame.night else { return scene }
        let period = Double(FlowScene.period)
        let dotColor = pal.dark ? pal.goldBright : HoloPalette(dark: false).hex(0xFFC83D)
        let edge: CGColor? = pal.dark ? nil : HoloPalette(dark: false).hex(0x4A2C00, 0.75).cg
        func flow(_ pts: [V3], cum: [Double], ratedKW: Double, speedFrac: Double, base: Double) {
            guard pts.count > 1, speedFrac > 0.003 else { return }
            // Rounded to 0.5 px/s so small power changes do not rebuild the layers.
            let speed = ((17.3 + 61.7 * min(1, speedFrac)) * 2).rounded() / 2
            var length = 0.0
            for i in 0..<(pts.count - 1) {
                let a = p(pts[i]), b = p(pts[i + 1])
                let f = min(1, max(0, cum[i] / max(0.05, ratedKW)))
                defer { length += hypot(b.x - a.x, b.y - a.y) }
                guard f > 0.002 else { continue }
                let fq = (f * 20).rounded() / 20
                scene.segments.append(.init(a: a, b: b, width: base * (0.7 + 1.2 * fq),
                                            color: dotColor.opacity(0.55 + 0.45 * fq).cg, edge: edge,
                                            phase: CGFloat(length.truncatingRemainder(dividingBy: period)), speed: speed))
            }
        }
        for c in geo.circuits {
            var acc = 0.0
            let cum = c.adds.map { s -> Double in if let s { acc += frame.kW[s] ?? 0 }; return acc }
            let rated = Double(max(1, c.serials.count)) * nameplateKW
            flow(c.vertices, cum: cum, ratedKW: rated, speedFrac: acc / rated, base: 1.6)
        }
        let rated = max(0.3, Double(geo.panels.count) * nameplateKW)
        flow(geo.trunk, cum: Array(repeating: frame.totalKW, count: geo.trunk.count), ratedKW: rated, speedFrac: frame.totalKW / rated, base: 3)
        return scene
    }

    /// Selected unconfirmed panel: dashed arcs to arrays of other orientations it might belong to.
    func drawSelectionLinks(_ ctx: inout GraphicsContext) {
        guard let sel = selected, let o = orientations[sel], !o.confirmed,
              let panel = geo.panels.first(where: { $0.serial == sel }) else { return }
        for f in PanelOrientation.Facing.allCases where f != panel.facing && o.probability(f) >= 0.08 {
            let targets = geo.arrayCenters.filter { geo.arrayFacing[$0.key] == f }.map(\.value)
            guard let target = targets.min(by: { hypot($0.x - panel.center.x, $0.y - panel.center.y) < hypot($1.x - panel.center.x, $1.y - panel.center.y) })
            else { continue }
            let mid = panel.center.lerp(target, 0.5) + V3(x: 0, y: 0, z: 3)
            var path = Path(); path.move(to: p(panel.center)); path.addQuadCurve(to: p(target), control: p(mid))
            let col = pal.facing(f)
            ctx.stroke(path, with: .color(col.opacity(0.85)), style: StrokeStyle(lineWidth: 1.4, dash: [5, 4]))
            let lp = p(panel.center.lerp(target, 0.5) + V3(x: 0, y: 0, z: 1.6))
            ctx.draw(Text("\(f.title) \(Int((o.probability(f) * 100).rounded()))%").font(.system(size: 10, weight: .semibold, design: .monospaced))
                .foregroundColor(col), at: lp)
        }
    }

    /// Topmost panel under a point.
    func hit(_ point: CGPoint) -> String? {
        geo.panels.map { ($0, cam.project($0.center, size).1) }.sorted { $0.1 < $1.1 }
            .first { polyline($0.0.corners, closed: true).contains(point) }?.0.serial
    }
}
