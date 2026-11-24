import AppKit
import SwiftUI
import SunPulseClient
import SunPulseKit

/// Panels page: the roof hologram (replaces the heat map there), with the circuit card, the array
/// summary and a timeline that replays today from the recorded history.
struct RoofHologramCard: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.controlActiveState) private var activeState

    enum ViewMode: String, CaseIterable, Identifiable { case top, perspective, orbit
        var id: String { rawValue }
        var title: String { LD("roof.view." + rawValue) }
    }

    @State private var camera = RoofCameraBox()
    @State private var viewMode: ViewMode = .perspective
    @AppStorage("roof.colorMode") private var modeRaw = RoofColorMode.power.rawValue
    @State private var dragStart: RoofCamera?
    @State private var zoomStart: Double?
    @State private var fast = false
    @State private var calmTask: Task<Void, Never>?
    @State private var hovering = false
    @State private var scrollMonitor: Any?
    @State private var curves: [String: [APIInverterPoint]] = [:]
    @State private var replay: Date?
    @State private var playing = false
    @State private var player: Task<Void, Never>?

    private var mode: RoofColorMode { RoofColorMode(rawValue: modeRaw) ?? .power }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            if let layout = model.roofLayout, !model.orientations.isEmpty {
                let geo = RoofGeometry(layout: layout, orientations: model.orientations)
                // Side by side when there is room; with the inspector open the side column moves below.
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: 12) {
                        hologram(geo).frame(minWidth: 620, maxWidth: .infinity, minHeight: 460)
                        sideColumn(geo).frame(width: 268)
                    }
                    VStack(alignment: .leading, spacing: 12) {
                        hologram(geo).frame(maxWidth: .infinity, minHeight: 460)
                        sideColumn(geo)
                    }
                }
                timeline
            } else {
                VStack(spacing: 6) {
                    Image(systemName: "house.and.flag").font(.system(size: 22)).foregroundStyle(T.text3)
                    Text(L("roof.empty")).font(.system(size: 13, weight: .semibold)).foregroundStyle(T.text)
                    Text(L("roof.empty.detail")).font(.system(size: 11)).foregroundStyle(T.text2).multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity, minHeight: 220)
            }
        }
        .card()
        .task { // today's curves for the replay; refreshed every 5 minutes while the page is open
            while !Task.isCancelled {
                await loadCurves()
                // Until the panel list has arrived, try again soon.
                try? await Task.sleep(nanoseconds: curves.isEmpty ? 3_000_000_000 : 300_000_000_000)
            }
        }
        .onAppear { applyLaunchOverrides() }
        .onDisappear { player?.cancel(); if let m = scrollMonitor { NSEvent.removeMonitor(m); scrollMonitor = nil } }
    }

    // MARK: Header

    var header: some View {
        let frame = makeFrame()
        let confirmed = model.orientations.filter(\.confirmed).count
        return HStack(spacing: 10) {
            CardTitle(text: L("roof.title"))
            Spacer()
            stat(L("roof.stat.power"), frame.night ? "—" : frame.totalKW.fixed(2), "kW", T.solar)
            stat(L("roof.stat.today"), frame.kWh.values.reduce(0, +).fixed(2), "kWh", T.export)
            stat(L("roof.stat.confirmed"), "\(confirmed)", "/ \(max(model.orientations.count, model.panelSummary.panels.count))", T.text)
            Picker("", selection: Binding(get: { viewMode }, set: { setView($0) })) {
                ForEach(ViewMode.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented).labelsHidden().fixedSize()
            Picker("", selection: $modeRaw) {
                ForEach(RoofColorMode.allCases) { Text($0.title).tag($0.rawValue) }
            }
            .labelsHidden().fixedSize()
        }
    }

    func stat(_ title: String, _ value: String, _ unit: String, _ color: Color) -> some View {
        VStack(alignment: .trailing, spacing: 0) {
            Text(title).font(.system(size: 9)).foregroundStyle(T.text3)
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(value).font(T.mono(13, .semibold)).foregroundStyle(color)
                Text(unit).font(T.mono(9)).foregroundStyle(T.text3)
            }
        }
        .padding(.trailing, 6)
    }

    // MARK: Hologram

    func hologram(_ geo: RoofGeometry) -> some View {
        let pal = HoloPalette(dark: scheme == .dark)
        let frame = makeFrame()
        let orientations = Dictionary(model.orientations.map { ($0.serial, $0) }, uniquingKeysWith: { a, _ in a })
        let labels = Dictionary(model.panelSummary.panels.map { ($0.id, $0.label) }, uniquingKeysWith: { a, _ in a })
        let track = sunTrack()
        let animating = fast || playing || (camera.orbit && !reduceMotion)
        // Idle: a slow tick for the current flow and the status light; nothing at all with Reduce
        // Motion or at night (the view then redraws only when its data changes).
        // …and none while the window is in the background.
        let idleFlow = !reduceMotion && !frame.night && activeState != .inactive
        let selected = model.selectedPanel
        func renderer(_ size: CGSize, _ t: Date, _ layer: RoofRenderer.Layer) -> RoofRenderer {
            var r = RoofRenderer(geo: geo, cam: camera.current, size: size, pal: pal, frame: frame, mode: mode,
                                 orientations: orientations, labels: labels, confidence: { model.confidence($0) },
                                 selected: selected, sunTrack: track, t: t.timeIntervalSinceReferenceDate, motion: !reduceMotion)
            r.layer = layer
            return r
        }
        return GeometryReader { box in
            ZStack {
                if animating {
                    TimelineView(.animation(minimumInterval: 1.0 / 60, paused: false)) { tl in
                        Canvas { ctx, size in
                            camera.step(tl.date, instant: reduceMotion)
                            var c = ctx; renderer(size, tl.date, .all).draw(&c)
                        }
                    }
                } else {
                    // Idle: the scene is drawn once per data change; only the light overlay ticks.
                    Canvas { ctx, size in
                        camera.step(Date(), instant: true)
                        var c = ctx; renderer(size, Date(), .base).draw(&c)
                    }
                    if idleFlow {
                        TimelineView(.animation(minimumInterval: 1.0 / 6, paused: false)) { tl in
                            Canvas { ctx, size in var c = ctx; renderer(size, tl.date, .dynamic).draw(&c) }
                        }
                    } else if !reduceMotion, geo.pvs6 != nil, frame.isLive {
                        // Night: just the status light, once a second.
                        TimelineView(.periodic(from: .now, by: 0.5)) { tl in
                            Canvas { ctx, size in
                                var r = renderer(size, tl.date, .dynamic); r.frame.totalKW = 0
                                var c = ctx; if let pvs = geo.pvs6 { r.drawStatusLight(&c, pvs) }
                            }
                        }
                    }
                }
            }
            .background(
                RadialGradient(colors: pal.background, center: .init(x: 0.5, y: 0.45), startRadius: 10,
                               endRadius: max(box.size.width, box.size.height) * 0.75)
            )
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(pal.cyan.opacity(0.25)))
            .overlay(alignment: .topLeading) { infoBar(frame, pal) }
            .overlay(alignment: .bottomLeading) { legend(pal) }
            .contentShape(Rectangle())
            .gesture(dragGesture.simultaneously(with: zoomGesture))
            .simultaneousGesture(SpatialTapGesture().onEnded { v in
                let r = RoofRenderer(geo: geo, cam: camera.current, size: box.size, pal: pal, frame: frame, mode: mode,
                                     orientations: orientations, labels: labels, confidence: { model.confidence($0) },
                                     selected: nil, sunTrack: [], t: 0, motion: false)
                if let hit = r.hit(v.location) { model.selectedPanel = hit } else { model.selectedPanel = nil }
            })
            .onHover { hovering = $0; installScrollMonitor() }
        }
    }

    func infoBar(_ frame: RoofFrame, _ pal: HoloPalette) -> some View {
        let time = Self.hm(frame.time, model.siteTimeZone)
        let text = frame.night
            ? String(format: L("roof.info.night"), time)
            : String(format: L("roof.info.sun"), Int(frame.sun.azimuth.rounded()), Int(frame.sun.elevation.rounded()), time)
        return HStack(spacing: 6) {
            Text(text).font(T.mono(11, .medium)).foregroundStyle(frame.night ? pal.text : pal.goldBright)
            if !frame.isLive { Text(L("roof.replay")).font(T.mono(9, .bold)).foregroundStyle(pal.cyanBright)
                .padding(.horizontal, 5).padding(.vertical, 1).background(Capsule().fill(pal.cyan.opacity(0.18))) }
        }
        .padding(.horizontal, 9).padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 7).fill(pal.background[1].opacity(0.75)))
        .padding(10)
    }

    func legend(_ pal: HoloPalette) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Capsule().fill(pal.goldBright).frame(width: 18, height: 3)
                Text(L("roof.legend.current")).foregroundStyle(pal.goldBright)
                Rectangle().stroke(style: StrokeStyle(lineWidth: 1, dash: [2, 2])).foregroundStyle(pal.purple).frame(width: 16, height: 0.5)
                Text(L("roof.legend.monitor")).foregroundStyle(pal.purple)
            }
            HStack(spacing: 6) {
                switch mode {
                case .power, .energy:
                    LinearGradient(colors: [pal.power(0), pal.power(0.5), pal.power(1)], startPoint: .leading, endPoint: .trailing)
                        .frame(width: 70, height: 6).clipShape(Capsule())
                    Text(mode == .power ? "0–327 W" : L("roof.legend.energy")).foregroundStyle(pal.text.opacity(0.8))
                case .confidence:
                    ForEach([(pal.cyan, L("roof.conf.confirmed")), (pal.green, "≥90%"), (pal.gold, "70–90%"), (pal.orange, "<70%")], id: \.1) { c, t in
                        Circle().fill(c).frame(width: 7, height: 7); Text(t).foregroundStyle(pal.text.opacity(0.8))
                    }
                }
            }
            Text(L("roof.legend.spacing")).foregroundStyle(pal.text.opacity(0.55))
        }
        .font(.system(size: 9.5))
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 7).fill(pal.background[1].opacity(0.7)))
        .padding(10)
    }

    // MARK: Side column: circuits, arrays, bulk actions

    func sideColumn(_ geo: RoofGeometry) -> some View {
        let frame = makeFrame()
        return VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 8) {
                CardTitle(text: L("roof.circuit"))
                ForEach(geo.circuits, id: \.name) { c in
                    let w = c.serials.reduce(0) { $0 + (frame.kW[$1] ?? 0) } * 1000
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text(String(format: L("roof.circuit.name"), c.name)).font(.system(size: 12, weight: .semibold))
                            if c.inferred { Text(L("roof.inferred")).font(.system(size: 9)).foregroundStyle(T.warn) }
                            Spacer()
                            Text("\(Int(w.rounded())) W").font(T.mono(11, .semibold)).foregroundStyle(T.solar)
                        }
                        HStack {
                            Text(c.arrays.joined(separator: " → ")).font(T.mono(9.5)).foregroundStyle(T.text2)
                            Spacer()
                            Text(String(format: L("roof.circuit.panels"), c.serials.count) + " · " + (w / geo.acVolts).fixed(2) + " A")
                                .font(T.mono(9.5)).foregroundStyle(T.text2)
                        }
                    }
                }
                Text(L("roof.circuit.source")).font(.system(size: 9.5)).foregroundStyle(T.text3).fixedSize(horizontal: false, vertical: true)
            }
            Divider().overlay(T.stroke)
            VStack(alignment: .leading, spacing: 6) {
                CardTitle(text: L("roof.arrays"))
                Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 4) {
                    GridRow {
                        Text(L("roof.col.array")); Text(L("roof.col.facing")); Text(L("roof.col.count")).gridColumnAlignment(.trailing)
                        Text("W").gridColumnAlignment(.trailing); Text(L("roof.col.confirmed")).gridColumnAlignment(.trailing)
                    }
                    .font(.system(size: 9)).foregroundStyle(T.text3)
                    ForEach(model.roofLayout?.arrays ?? [], id: \.group) { a in
                        let rows = model.orientations.filter { $0.array == a.group }
                        GridRow {
                            Text(a.group).font(T.mono(10, .medium))
                            Text(PanelOrientation.Facing(azimuth: a.azimuth)?.title ?? "—").font(.system(size: 10))
                            Text("\(rows.count)").font(T.mono(10))
                            Text("\(Int((rows.reduce(0) { $0 + (frame.kW[$1.serial] ?? 0) } * 1000).rounded()))").font(T.mono(10))
                            Text("\(rows.filter(\.confirmed).count)").font(T.mono(10))
                        }
                    }
                }
                Text(L("roof.slotOrder")).font(.system(size: 9.5)).foregroundStyle(T.text3)
            }
            Divider().overlay(T.stroke)
            VStack(alignment: .leading, spacing: 6) {
                let high = model.orientations.filter { !$0.confirmed && model.confidence($0) >= 0.9 }.count
                Button { model.acceptHighConfidence() } label: {
                    Label(String(format: L("roof.acceptHigh"), high), systemImage: "checkmark.seal")
                }
                .disabled(high == 0)
                Button(role: .destructive) { model.clearConfirmations() } label: {
                    Label(L("roof.clear"), systemImage: "arrow.uturn.backward")
                }
                .disabled(!model.orientations.contains(where: \.confirmed))
            }
            .controlSize(.small)
            Spacer(minLength: 0)
        }
    }

    // MARK: Timeline

    var timeline: some View {
        let tz = model.siteTimeZone
        let start = LocalDay.start(Date()), now = Date()
        let span = max(60, now.timeIntervalSince(start))
        let sun = model.sunWindow
        return HStack(spacing: 10) {
            Button { togglePlay() } label: { Label(playing ? L("roof.pause") : L("roof.play"), systemImage: playing ? "pause.fill" : "play.fill") }
                .controlSize(.small)
            GeometryReader { g in
                let w = g.size.width
                let x = CGFloat(((replay ?? now).timeIntervalSince(start)) / span) * w
                ZStack(alignment: .leading) {
                    Capsule().fill(T.track).frame(height: 4)
                    ForEach([sun.rise, sun.set], id: \.self) { d in
                        if d > start && d < now {
                            let sx = CGFloat(d.timeIntervalSince(start) / span) * w
                            Image(systemName: d == sun.rise ? "sunrise.fill" : "sunset.fill").font(.system(size: 9))
                                .foregroundStyle(T.solar).position(x: sx, y: 2)
                            Rectangle().fill(T.solar.opacity(0.6)).frame(width: 1, height: 10).position(x: sx, y: 13)
                        }
                    }
                    Capsule().fill(T.solar.opacity(0.5)).frame(width: max(0, x), height: 4).offset(y: 6)
                    Circle().fill(T.solar).frame(width: 12, height: 12).position(x: x, y: 8)
                }
                .frame(height: 16).frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                    stopPlay()
                    let f = max(0, min(1, v.location.x / w))
                    let t = start.addingTimeInterval(span * f)
                    replay = t >= now.addingTimeInterval(-90) ? nil : t
                })
            }
            .frame(height: 22)
            Text(replay.map { Self.hm($0, tz) } ?? L("roof.live")).font(T.mono(11, .medium)).foregroundStyle(replay == nil ? T.export : T.text)
                .frame(width: 46, alignment: .trailing)
            Button(L("roof.now")) { stopPlay(); replay = nil }.controlSize(.small).disabled(replay == nil)
        }
    }

    func togglePlay() {
        if playing { stopPlay(); return }
        let start = LocalDay.start(Date())
        if replay == nil { replay = model.sunWindow.rise > start ? model.sunWindow.rise : start }
        playing = true
        player = Task { @MainActor in
            while !Task.isCancelled, let t = replay {
                try? await Task.sleep(nanoseconds: 50_000_000)
                let next = t.addingTimeInterval(150)
                if next >= Date() { replay = nil; break }
                replay = next
            }
            playing = false
        }
    }

    func stopPlay() { player?.cancel(); player = nil; playing = false }

    // MARK: Data

    /// The frame at the displayed time: live values, or today's recorded curves (no simulation).
    func makeFrame() -> RoofFrame {
        let loc = model.location
        if let t = replay {
            var f = RoofFrame(time: t, isLive: false)
            for (serial, pts) in curves {
                f.kW[serial] = Self.interpolate(pts, at: t)
                f.kWh[serial] = Self.integrate(pts, until: t)
            }
            finish(&f, loc)
            return f
        }
        let s = model.panelSummary
        var f = RoofFrame(time: Date(), isLive: true)
        for p in s.panels {
            f.kW[p.id] = p.isReporting ? p.inverter.acKW : 0
            f.kWh[p.id] = p.inverter.todayKWh ?? 0
        }
        f.gatewayOnline = model.connection == .online
        finish(&f, loc)
        return f
    }

    private func finish(_ f: inout RoofFrame, _ loc: SiteLocation) {
        f.sun = ArrayModel.sun(at: f.time, latitude: loc.latitude, longitude: loc.longitude)
        if f.night { for k in f.kW.keys { f.kW[k] = 0 } }
        f.totalKW = f.kW.values.reduce(0, +)
        for o in model.orientations { f.arrayKW[o.array, default: 0] += f.kW[o.serial] ?? 0 }
    }

    static func interpolate(_ pts: [APIInverterPoint], at t: Date) -> Double {
        let ts = Int64(t.timeIntervalSince1970)
        guard let i = pts.firstIndex(where: { $0.ts >= ts }) else { return 0 } // after the last point: nothing recorded
        if i == 0 { return pts[0].ts - ts < 600 ? pts[0].kW : 0 }
        let a = pts[i - 1], b = pts[i]
        guard b.ts - a.ts <= 900 else { return 0 } // a gap: no data, not a guess
        let k = Double(ts - a.ts) / Double(max(1, b.ts - a.ts))
        return a.kW + (b.kW - a.kW) * k
    }

    static func integrate(_ pts: [APIInverterPoint], until t: Date) -> Double {
        let ts = Int64(t.timeIntervalSince1970)
        var e = 0.0
        for i in 1..<max(1, pts.count) where pts[i - 1].ts < ts {
            let a = pts[i - 1], b = pts[i]
            guard b.ts - a.ts <= 900 else { continue }
            let end = min(b.ts, ts)
            let kb = a.kW + (b.kW - a.kW) * Double(end - a.ts) / Double(max(1, b.ts - a.ts))
            e += (a.kW + kb) / 2 * Double(end - a.ts) / 3600
        }
        return e
    }

    func loadCurves() async {
        let serials = model.panelSummary.panels.map(\.id)
        guard !serials.isEmpty else { return }
        let c = model.client(), start = LocalDay.start(Date()), end = Date().addingTimeInterval(60)
        let result = await withTaskGroup(of: (String, [APIInverterPoint]).self) { g in
            for s in serials { g.addTask { (s, (try? await c.inverterHistory(serial: s, from: start, to: end)) ?? []) } }
            var out: [String: [APIInverterPoint]] = [:]
            for await (s, p) in g { out[s] = p }
            return out
        }
        curves = result
        if let t = pendingReplay, replay == nil { replay = t; pendingReplay = nil }
        if let label = pendingSelect, let p = model.panelSummary.panels.first(where: { $0.label == label }) {
            model.selectedPanel = p.id; pendingSelect = nil
        }
    }

    /// Today's sun path at 13 m (above the horizon), for the dashed gold track.
    func sunTrack() -> [V3] {
        let loc = model.location
        let start = LocalDay.start(Date())
        return stride(from: 0.0, through: 86_400, by: 600).compactMap { s in
            let sun = ArrayModel.sun(at: start.addingTimeInterval(s), latitude: loc.latitude, longitude: loc.longitude)
            guard sun.elevation > -1 else { return nil }
            let el = max(0, sun.elevation) * .pi / 180, az = sun.azimuth * .pi / 180
            return V3(x: 13 * cos(el) * sin(az), y: 13 * cos(el) * cos(az), z: 13 * sin(el))
        }
    }

    static func hm(_ d: Date, _ tz: TimeZone) -> String {
        var c = Calendar(identifier: .gregorian); c.timeZone = tz
        let x = c.dateComponents([.hour, .minute], from: d)
        return String(format: "%02d:%02d", x.hour ?? 0, x.minute ?? 0)
    }

    // MARK: Camera and gestures

    func setView(_ m: ViewMode) {
        viewMode = m
        camera.orbit = m == .orbit
        let zoom = camera.target.zoom
        switch m {
        case .top: camera.target = RoofCamera(yaw: 0, pitch: .pi / 2, zoom: min(zoom, 0.85)) // the whole compass fits
        case .perspective, .orbit:
            camera.target = RoofCamera(yaw: RoofCamera.perspective.yaw, pitch: RoofCamera.perspective.pitch, zoom: zoom)
        }
        if m == .orbit { camera.target.yaw = camera.current.yaw }
        kick()
    }

    /// Full frame rate for a moment after an interaction (the camera eases toward its target).
    func kick() {
        fast = true
        calmTask?.cancel()
        calmTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            if !Task.isCancelled { fast = false }
        }
    }

    var dragGesture: some Gesture {
        DragGesture(minimumDistance: 3).onChanged { v in
            if dragStart == nil { dragStart = camera.target; if camera.orbit { camera.orbit = false; viewMode = .perspective } }
            guard let s = dragStart else { return }
            camera.target.yaw = s.yaw - Double(v.translation.width) * 0.008
            camera.target.pitch = min(RoofCamera.pitchRange.upperBound, max(RoofCamera.pitchRange.lowerBound, s.pitch + Double(v.translation.height) * 0.006))
            kick()
        }
        .onEnded { _ in dragStart = nil }
    }

    var zoomGesture: some Gesture {
        MagnifyGesture().onChanged { v in
            if zoomStart == nil { zoomStart = camera.target.zoom }
            setZoom((zoomStart ?? 1) * v.magnification)
        }
        .onEnded { _ in zoomStart = nil }
    }

    func setZoom(_ z: Double) {
        camera.target.zoom = min(RoofCamera.zoomRange.upperBound, max(RoofCamera.zoomRange.lowerBound, z))
        kick()
    }

    func installScrollMonitor() {
        guard scrollMonitor == nil else { return }
        scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { e in
            guard hovering else { return e }
            let dy = e.hasPreciseScrollingDeltas ? e.scrollingDeltaY * 0.004 : e.scrollingDeltaY * 0.06
            setZoom(camera.target.zoom * (1 + dy))
            return nil
        }
    }

    // Debug / Dev builds: `-SunPulseRoofReplay HH:mm`, `-SunPulseRoofView top|perspective|orbit`,
    // `-SunPulseRoofMode power|energy|confidence`, `-SunPulseRoofSelect P05` (for screenshots).
    @State private var pendingReplay: Date?
    @State private var pendingSelect: String?
    func applyLaunchOverrides() {
        #if DEBUG || SUNPULSE_DEV
        let d = UserDefaults.standard
        if let v = d.string(forKey: "SunPulseRoofView").flatMap(ViewMode.init(rawValue:)) { setView(v); camera.current = camera.target }
        if let m = d.string(forKey: "SunPulseRoofMode"), RoofColorMode(rawValue: m) != nil { modeRaw = m }
        if let hm = d.string(forKey: "SunPulseRoofReplay") {
            let parts = hm.split(separator: ":").compactMap { Double($0) }
            if parts.count == 2 {
                var c = Calendar(identifier: .gregorian); c.timeZone = model.siteTimeZone
                let t = c.startOfDay(for: Date()).addingTimeInterval(parts[0] * 3600 + parts[1] * 60)
                if t < Date() { if curves.isEmpty { pendingReplay = t } else { replay = t } }
            }
        }
        pendingSelect = d.string(forKey: "SunPulseRoofSelect")
        #endif
    }
}

/// Inspector section for the selected panel: inferred array, probabilities, confirm / move.
struct PanelOrientationSection: View {
    @Environment(AppModel.self) private var model
    var serial: String
    var peak: (Date, Double)?

    var body: some View {
        if let o = model.orientations.first(where: { $0.serial == serial }) {
            let conf = model.confidence(o)
            let facing = model.facing(ofArray: o.array)
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    CardTitle(text: L("roof.inspector.title"))
                    Spacer()
                    Text(o.confirmed ? L("roof.conf.confirmed") : L("roof.inferred"))
                        .font(.system(size: 10, weight: .semibold))
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Capsule().fill((o.confirmed ? T.export : T.warn).opacity(0.16)))
                        .foregroundStyle(o.confirmed ? T.export : T.warn)
                }
                HStack(alignment: .firstTextBaseline) {
                    // Arrays of the same orientation cannot be told apart by the sun: show them together.
                    let same = (model.roofLayout?.arrays ?? []).filter { PanelOrientation.Facing(azimuth: $0.azimuth) == facing }.map(\.group)
                    Text(Self.arrayTitle(same.count > 1 ? same.joined(separator: " / ") : o.array, facing)).font(.system(size: 13, weight: .semibold))
                    Spacer()
                    Text("\(Int((conf * 100).rounded()))%").font(T.mono(13, .semibold))
                        .foregroundStyle(o.confirmed ? T.export : conf >= 0.9 ? T.export : conf >= 0.7 ? T.solar : T.alert)
                }
                ForEach(PanelOrientation.Facing.allCases, id: \.self) { f in
                    let p = o.probability(f)
                    HStack(spacing: 6) {
                        Text(f.title).font(.system(size: 10)).frame(width: 22, alignment: .leading)
                        GeometryReader { g in
                            ZStack(alignment: .leading) {
                                Capsule().fill(T.track)
                                Capsule().fill(Self.color(f)).frame(width: max(2, g.size.width * p))
                            }
                        }
                        .frame(height: 6)
                        Text("\(Int((p * 100).rounded()))%").font(T.mono(10)).frame(width: 34, alignment: .trailing)
                    }
                }
                if let (t, kw) = peak {
                    Text(String(format: L("roof.inspector.peak"), Clock.hm(t), (kw * 1000).fixed(0)))
                        .font(.system(size: 10.5)).foregroundStyle(T.text2)
                }
                HStack {
                    if !o.confirmed, let facing {
                        Button(String(format: L("roof.confirmIn"), facing.title)) { model.confirmPanel(serial) }
                    }
                    Menu(L("roof.moveTo")) {
                        ForEach(model.roofLayout?.arrays.filter { $0.group != o.array } ?? [], id: \.group) { a in
                            let f = PanelOrientation.Facing(azimuth: a.azimuth)
                            Button(Self.arrayTitle(a.group, f) + " · " + "\(Int((f.map { o.probability($0) } ?? 0) * 100))%") {
                                model.movePanel(serial, to: a.group)
                            }
                        }
                    }
                    .fixedSize()
                }
                .controlSize(.small)
                Text(L("roof.slotOrder")).font(.system(size: 9.5)).foregroundStyle(T.text3)
            }
        }
    }

    static func arrayTitle(_ array: String, _ f: PanelOrientation.Facing?) -> String {
        array + (f.map { " · " + $0.title } ?? "")
    }

    static func color(_ f: PanelOrientation.Facing) -> Color {
        switch f { case .south: T.solar; case .west: Color(red: 0.31, green: 0.89, blue: 1); case .east: Color(red: 0.63, green: 0.52, blue: 1); case .north: T.export }
    }
}
