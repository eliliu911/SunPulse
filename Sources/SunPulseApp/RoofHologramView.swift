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
    /// The window is on screen (not minimised, hidden or fully covered).
    @State private var windowVisible = true

    enum ViewMode: String, CaseIterable, Identifiable { case top, perspective, orbit
        var id: String { rawValue }
        var title: String { LD("roof.view." + rawValue) }
        var icon: String {
            switch self { case .top: "square.dashed"; case .perspective: "cube"; case .orbit: "rotate.3d" }
        }
    }

    @State private var camera = RoofCameraBox()
    @State private var viewMode: ViewMode = .perspective
    @AppStorage("roof.colorMode") private var modeRaw = RoofColorMode.power.rawValue
    /// Thermal view on top of the colour mode (remembered).
    @AppStorage("roof.thermal") private var thermal = false
    /// Moon path layer (remembered).
    @AppStorage("roof.moon") private var showMoon = true
    /// Wall equipment text cards always shown (remembered); off = only the hovered box's card.
    @AppStorage("roof.deviceLabels") private var deviceLabels = false
    /// The wall box under the pointer (index into `RoofGeometry.boxes`) and the pending hide.
    @State private var hoverBox: Int?
    @State private var hoverHide: Task<Void, Never>?
    /// Dev screenshots: a hover set by `-SunPulseRoofHoverBox` ignores the real pointer.
    @State private var hoverPinned = false
    /// The replayed day (`YYYY-MM-DD`, local); nil = today, which can also be live.
    @State private var day: String?
    /// Days the calendar offers (today plus past days with per-panel data).
    @State private var days = ReplayDays(timestamps: [], now: Date())
    /// The replayed past day's total power (today uses the live `model.todayPower`).
    @State private var dayPower: [APIPowerPoint] = []
    @State private var dayCache = DayCache<DayData>(capacity: 4)
    @State private var loadingDay = false
    struct DayData { var curves: [String: [APIInverterPoint]]; var power: [APIPowerPoint] }
    @State private var dragLast: CGPoint?
    @State private var zoomStart: Double?
    @State private var fast = false
    @State private var calmTask: Task<Void, Never>?
    @State private var hovering = false
    @State private var scrollGate = ScrollGate()
    @State private var scrollMonitor: Any?
    @State private var curves: [String: [APIInverterPoint]] = [:]
    @State private var replay: Date?
    @State private var playing = false
    @AppStorage("roof.playSpeed") private var speed = 1
    @State private var player: Task<Void, Never>?

    private var mode: RoofColorMode { RoofColorMode(rawValue: modeRaw) ?? .power }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            if let layout = model.roofLayout, !model.orientations.isEmpty {
                let geo = RoofGeometry(layout: layout, orientations: model.orientations, azimuthOffset: model.roofAzimuthOffset)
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
        .task(id: day) {
            if let d = day { await loadDay(d); return }
            // Today's curves for the replay; refreshed every 5 minutes while the page is open.
            while !Task.isCancelled {
                await loadCurves()
                // Until the panel list has arrived, try again soon.
                try? await Task.sleep(nanoseconds: curves.isEmpty ? 3_000_000_000 : 300_000_000_000)
            }
        }
        .task { await loadDays() }
        // A replay time must belong to the displayed day (today: not after now).
        .onChange(of: replay) { _, r in
            guard let r else { return }
            let d = scrubberDay
            if d.isToday {
                if r < d.start || r > Date() { replay = nil }
            } else if r < d.start || r >= d.end {
                replay = min(max(r, d.start), d.end.addingTimeInterval(-60))
            }
        }
        .onAppear { applyLaunchOverrides() }
        .onDisappear {
            // Leaving the page goes back to live today.
            player?.cancel(); playing = false; replay = nil; day = nil
            if let m = scrollMonitor { NSEvent.removeMonitor(m); scrollMonitor = nil }
        }
    }

    // MARK: Header

    var header: some View {
        let frame = makeFrame()
        let confirmed = model.orientations.filter(\.confirmed).count
        let views = ViewMode.allCases.map { CapsuleSegments<ViewMode>.Item(value: $0, title: $0.title, icon: $0.icon) }
        let modes = RoofColorMode.allCases.map { CapsuleSegments<String>.Item(value: $0.rawValue, title: $0.title, icon: $0.icon) }
        let viewBinding = Binding(get: { viewMode }, set: { setView($0) })
        let stats = HStack(spacing: 8) {
            StatTile(label: L("roof.stat.power"), value: frame.night ? "—" : frame.totalKW.fixed(2), unit: "kW", color: T.solar)
            StatTile(label: L("roof.stat.today"), value: frame.kWh.values.reduce(0, +).fixed(2), unit: "kWh", color: T.export)
            StatTile(label: L("roof.stat.confirmed"), value: "\(confirmed)",
                     unit: "/ \(max(model.orientations.count, model.panelSummary.panels.count))", color: T.text)
        }
        // Full labels when there is room; otherwise icons with tooltips, then a second row.
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                CardTitle(text: L("roof.title")); Spacer(minLength: 8); stats
                CapsuleSegments(items: views, selection: viewBinding)
                CapsuleSegments(items: modes, selection: $modeRaw).opacity(thermal ? 0.5 : 1)
                ThermalToggle(on: $thermal)
                MoonToggle(on: $showMoon)
                DeviceLabelsToggle(on: $deviceLabels)
            }
            HStack(spacing: 10) {
                CardTitle(text: L("roof.title")); Spacer(minLength: 8); stats
                CapsuleSegments(items: views, selection: viewBinding, compact: true)
                CapsuleSegments(items: modes, selection: $modeRaw, compact: true).opacity(thermal ? 0.5 : 1)
                ThermalToggle(on: $thermal, compact: true)
                MoonToggle(on: $showMoon, compact: true)
                DeviceLabelsToggle(on: $deviceLabels, compact: true)
            }
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) { CardTitle(text: L("roof.title")); Spacer(minLength: 8); stats }
                HStack(spacing: 10) {
                    Spacer(minLength: 0)
                    CapsuleSegments(items: views, selection: viewBinding)
                    CapsuleSegments(items: modes, selection: $modeRaw).opacity(thermal ? 0.5 : 1)
                    ThermalToggle(on: $thermal)
                    MoonToggle(on: $showMoon)
                }
            }
        }
    }

    // MARK: Hologram

    func hologram(_ geo: RoofGeometry) -> some View {
        let pal = HoloPalette(dark: scheme == .dark)
        let frame = makeFrame()
        let orientations = Dictionary(model.orientations.map { ($0.serial, $0) }, uniquingKeysWith: { a, _ in a })
        let labels = Dictionary(model.panelSummary.panels.map { ($0.id, $0.label) }, uniquingKeysWith: { a, _ in a })
        let track = sunTrack()
        let moonTrack = showMoon ? moonSky(frame.time).track : []
        let animating = fast || playing || (camera.orbit && !reduceMotion)
        // The moving parts (scan ring, current flow, status light, sun halo) run on their own clock
        // whenever the window can be seen — whether or not anyone is interacting or the app is
        // frontmost — and stop only when the window is hidden / covered or with Reduce Motion.
        let dynamicPaused = reduceMotion || !windowVisible || model.windowMoving
        let selected = model.selectedPanel
        func renderer(_ size: CGSize, _ t: Date, _ layer: RoofRenderer.Layer) -> RoofRenderer {
            var r = RoofRenderer(geo: geo, cam: camera.current, size: size, pal: pal, frame: frame, mode: mode,
                                 orientations: orientations, labels: labels, confidence: { model.confidence($0) },
                                 selected: selected, sunTrack: track, t: t.timeIntervalSinceReferenceDate, motion: !reduceMotion)
            r.nameplateKW = model.colorScaleW / 1000
            r.layer = layer
            r.thermal = thermal
            r.moonTrack = moonTrack
            r.showMoon = showMoon
            r.boxLabels = deviceLabels
            r.hoverBox = hoverBox
            return r
        }
        return GeometryReader { box in
            let _ = scrollGate.frame = box.frame(in: .global)
            ZStack {
                if animating {
                    TimelineView(.animation(minimumInterval: 1.0 / 60, paused: model.windowMoving)) { tl in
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
                    // The moving parts run as Core Animation layers in the window server: no
                    // per-frame work in the app, smooth at the display rate, nothing while covered.
                    if !dynamicPaused {
                        RoofFlowLayer(scene: renderer(box.size, Date(), .dynamic).flowScene())
                    }
                }
                // Device labels off: each wall box's card fades in while the pointer is on the box.
                if !deviceLabels && !animating {
                    ForEach(geo.boxes.indices, id: \.self) { i in
                        Canvas { ctx, size in
                            var c = ctx; renderer(size, Date(), .boxLabel(i)).draw(&c)
                        }
                        .opacity(hoverBox == i ? 1 : 0)
                        .animation(.easeOut(duration: 0.15), value: hoverBox)
                        .allowsHitTesting(false)
                    }
                }
            }
            // No frame of its own: the card shows through, with only a faint glow at the centre.
            .background(
                RadialGradient(colors: [pal.cyan.opacity(pal.dark ? 0.10 : 0.07), pal.cyan.opacity(0)],
                               center: .init(x: 0.5, y: 0.53), startRadius: 0,
                               endRadius: min(box.size.width, box.size.height) * 0.62)
            )
            .overlay(alignment: .topLeading) { infoBar(frame, pal) }
            .overlay(alignment: .bottomLeading) { if thermal { thermalLegend(frame, pal) } else { legend(pal) } }
            .overlay { if thermal && frame.tempC.isEmpty { thermalEmpty(frame, pal) } }
            .contentShape(Rectangle())
            .gesture(dragGesture(box.size).simultaneously(with: zoomGesture))
            .simultaneousGesture(SpatialTapGesture().onEnded { v in
                let r = RoofRenderer(geo: geo, cam: camera.current, size: box.size, pal: pal, frame: frame, mode: mode,
                                     orientations: orientations, labels: labels, confidence: { model.confidence($0) },
                                     selected: nil, sunTrack: [], t: 0, motion: false)
                if let hit = r.hit(v.location) { model.selectedPanel = hit } else { model.selectedPanel = nil }
            })
            .onHover { h in hovering = h; installScrollMonitor() }
            .onContinuousHover { phase in
                guard !deviceLabels, !hoverPinned else { return }
                switch phase {
                case .active(let pt): setHoverBox(renderer(box.size, Date(), .base).boxHover(pt, current: hoverBox))
                case .ended: setHoverBox(nil)
                }
            }
            .background(WindowVisibility(visible: $windowVisible))
        }
    }

    /// Shows a box's card at once; hides it after a short grace, so a pointer crossing a gap or
    /// the leader line on the way to the card does not make it flicker.
    func setHoverBox(_ i: Int?) {
        if let i {
            hoverHide?.cancel(); hoverHide = nil
            if hoverBox != i { hoverBox = i }
        } else if hoverBox != nil, hoverHide == nil {
            hoverHide = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(180))
                guard !Task.isCancelled else { return }
                hoverBox = nil; hoverHide = nil
            }
        }
    }

    func infoBar(_ frame: RoofFrame, _ pal: HoloPalette) -> some View {
        let time = Self.hm(frame.time, model.siteTimeZone)
        let text = frame.night
            ? String(format: L("roof.info.night"), time)
            : String(format: L("roof.info.sun"), Int(frame.sun.azimuth.rounded()), Int(frame.sun.elevation.rounded()), time)
        let moonUp = showMoon ? frame.moon.flatMap { $0.altitude > -0.5 ? $0 : nil } : nil
        return HStack(spacing: 6) {
            Text(text).font(T.mono(11, .medium)).foregroundStyle(frame.night ? pal.text : pal.goldBright)
            if let m = moonUp {
                Text(String(format: L("roof.info.moon"), Int(m.azimuth.rounded()), Int(m.altitude.rounded())))
                    .font(T.mono(11, .medium)).foregroundStyle(pal.moon)
            }
            if showMoon, frame.eclipse != nil {
                Text(L("roof.moon.eclipse.now")).font(T.mono(9, .bold)).foregroundStyle(.white)
                    .padding(.horizontal, 5).padding(.vertical, 1).background(Capsule().fill(pal.eclipse))
            }
            if !frame.isLive { Text(L("roof.replay")).font(T.mono(9, .bold)).foregroundStyle(pal.cyanBright)
                .padding(.horizontal, 5).padding(.vertical, 1).background(Capsule().fill(pal.cyan.opacity(0.18))) }
        }
        .padding(.horizontal, 9).padding(.vertical, 5)
        .glassPlate()
    }

    /// Thermal legend: ramp with min / max, mean, hottest panel, hot spots, and what the value is.
    func thermalLegend(_ frame: RoofFrame, _ pal: HoloPalette) -> some View {
        let temps = frame.tempC
        let hottest = temps.max { $0.value < $1.value }
        let label = { (s: String) in model.panelSummary.panels.first { $0.id == s }?.label ?? "…" + s.suffix(4) }
        return VStack(alignment: .leading, spacing: 4) {
            if !temps.isEmpty { HStack(spacing: 6) {
                Text(frame.thermal.lo.fixed(0) + "°").foregroundStyle(pal.text.opacity(0.8))
                LinearGradient(stops: ThermalScale.stops.map { .init(color: ThermalScale.color($0.0), location: $0.0) },
                               startPoint: .leading, endPoint: .trailing)
                    .frame(width: 110, height: 7).clipShape(Capsule())
                Text(frame.thermal.hi.fixed(0) + "°C").foregroundStyle(pal.text.opacity(0.8))
            } }
            if !temps.isEmpty, let h = hottest {
                Text(String(format: L("roof.thermal.stats"), (temps.values.reduce(0, +) / Double(temps.count)).fixed(1), label(h.key), h.value.fixed(0)))
                    .foregroundStyle(pal.text.opacity(0.85))
            }
            ForEach(frame.hotspots.sorted { $0.value > $1.value }, id: \.key) { s, d in
                Text("⚠ " + String(format: L("roof.thermal.hotspot"), label(s), d.fixed(0)))
                    .font(.system(size: 9.5, weight: .semibold)).foregroundStyle(pal.red)
            }
            ForEach(frame.unjudged, id: \.self) { f in
                Text(String(format: L("roof.thermal.unjudged"), f.title)).foregroundStyle(pal.text.opacity(0.65))
            }
            Text(L("roof.thermal.note")).foregroundStyle(pal.text.opacity(0.55))
        }
        .font(.system(size: 9.5))
        .monospacedDigit()
        .padding(8)
        .glassPlate()
    }

    /// Thermal view without readings (night, or nothing recorded at this time).
    func thermalEmpty(_ frame: RoofFrame, _ pal: HoloPalette) -> some View {
        VStack(spacing: 4) {
            Label(frame.night ? L("roof.thermal.night") : L("roof.thermal.none"), systemImage: "thermometer.medium.slash")
                .font(.system(size: 12, weight: .semibold)).foregroundStyle(pal.text)
            Text(L("roof.thermal.scrubHint")).font(.system(size: 10)).foregroundStyle(pal.text.opacity(0.7))
        }
        .padding(.horizontal, 14).padding(.vertical, 9)
        .glassPlate()
        .allowsHitTesting(false)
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
                    Text(mode == .power ? "0–\(Int(model.colorScaleW)) W" : L("roof.legend.energy")).foregroundStyle(pal.text.opacity(0.8))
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
        .glassPlate()
    }

    // MARK: Side column: circuits, arrays, bulk actions

    func sideColumn(_ geo: RoofGeometry) -> some View {
        let frame = makeFrame()
        let pal = HoloPalette(dark: scheme == .dark)
        func watts(_ serials: [String]) -> Double { serials.reduce(0) { $0 + (frame.kW[$1] ?? 0) } * 1000 }
        let high = model.orientations.filter { !$0.confirmed && model.confidence($0) >= 0.9 }.count
        return VStack(alignment: .leading, spacing: 12) {
            // Circuits (only when the layout has them)
            if !geo.circuits.isEmpty {
                CollapsibleSubCard(id: "circuits", title: L("roof.circuit"),
                                   summary: frame.night ? nil : "\(Int(geo.circuits.reduce(0) { $0 + watts($1.serials) }.rounded())) W") {
                    ForEach(Array(geo.circuits.enumerated()), id: \.element.name) { i, c in
                        let w = watts(c.serials)
                        if i > 0 { Rectangle().fill(T.stroke).frame(height: 0.5) }
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                Text(String(format: L("roof.circuit.name"), c.name)).font(.system(size: 12.5, weight: .semibold))
                                if c.inferred { OutlineTag(text: L("roof.inferred")) }
                                Spacer(minLength: 4)
                                Text(frame.night ? "—" : "\(Int(w.rounded()))").font(T.mono(17, .semibold)).foregroundStyle(T.solar)
                                + Text(frame.night ? "" : " W").font(T.mono(10)).foregroundStyle(T.text3)
                            }
                            HStack(alignment: .firstTextBaseline) {
                                Text(c.arrays.joined(separator: " → ")).font(T.mono(9.5)).foregroundStyle(T.text2)
                                    .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                                Spacer(minLength: 6)
                                Text(String(format: L("roof.circuit.panels"), c.serials.count) + " · " + (w / geo.acVolts).fixed(2) + " A")
                                    .font(T.mono(9.5)).foregroundStyle(T.text2).fixedSize()
                            }
                        }
                    }
                    Text(L("roof.circuit.source")).font(.system(size: 9.5)).foregroundStyle(T.text3)
                        .lineSpacing(9.5 * 0.5).fixedSize(horizontal: false, vertical: true)
                }
            }
            // Array summary table
            CollapsibleSubCard(id: "arrays", title: L("roof.arrays"),
                               summary: "\(model.orientations.filter(\.confirmed).count)/\(model.orientations.count)", spacing: 8) {
                Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 0) {
                    GridRow {
                        Text(L("roof.col.array")); Text(L("roof.col.facing"))
                        Text(L("roof.col.count")).gridColumnAlignment(.trailing)
                        Text(L("roof.col.power")).gridColumnAlignment(.trailing)
                        Text(L("roof.col.confirmed")).gridColumnAlignment(.trailing)
                    }
                    .font(.system(size: 9)).foregroundStyle(T.text3).padding(.bottom, 5)
                    ForEach(model.roofLayout?.arrays ?? [], id: \.group) { a in
                        let rows = model.orientations.filter { $0.array == a.group }
                        let f = PanelOrientation.Facing(azimuth: a.azimuth)
                        Rectangle().fill(T.stroke).frame(height: 0.5).gridCellUnsizedAxes(.horizontal)
                        GridRow {
                            Text(a.group).font(T.mono(10.5, .medium))
                            HStack(spacing: 4) {
                                Circle().fill(f.map { pal.facing($0) } ?? T.text3).frame(width: 6, height: 6)
                                Text(f?.title ?? "—").font(.system(size: 10.5))
                            }
                            Text("\(rows.count)").font(T.mono(10.5))
                            Text(frame.night ? "—" : "\(Int(watts(rows.map(\.serial)).rounded())) W").font(T.mono(10.5))
                                .foregroundStyle(frame.night ? T.text3 : T.text)
                            Text("\(rows.filter(\.confirmed).count)/\(rows.count)").font(T.mono(10.5))
                        }
                        .padding(.vertical, 5)
                    }
                }
                .monospacedDigit()
                Text(L("roof.slotOrder")).font(.system(size: 9.5)).foregroundStyle(T.text3)
                    .lineSpacing(9.5 * 0.5).fixedSize(horizontal: false, vertical: true)
            }
            if showMoon { MoonCard(frame: frame, sky: moonSky(frame.time), timeZone: model.siteTimeZone) }
            // Actions
            CollapsibleSubCard(id: "actions", title: L("roof.actions"),
                               summary: high > 0 ? String(format: L("roof.actions.summary"), high) : nil) {
                WrapLayout(spacing: 8) {
                    Button { model.acceptHighConfidence() } label: {
                        Label(String(format: L("roof.acceptHigh"), high), systemImage: "checkmark.seal.fill")
                    }
                    .buttonStyle(HoloButtonStyle(primary: true))
                    .disabled(high == 0)
                    Button { model.clearConfirmations() } label: {
                        Label(L("roof.clear"), systemImage: "arrow.uturn.backward")
                    }
                    .buttonStyle(HoloButtonStyle(primary: false))
                    .disabled(!model.orientations.contains(where: \.confirmed))
                }
            }
            Spacer(minLength: 0)
        }
    }

    // MARK: Timeline

    var timeline: some View {
        RoofScrubber(replay: $replay, playing: playing, speed: $speed, togglePlay: togglePlay, stopPlay: stopPlay,
                     day: scrubberDay, backToLive: { selectDay(nil) },
                     dayPicker: AnyView(ReplayDayPicker(days: days, selected: day ?? days.today, loading: loadingDay,
                                                        select: { selectDay($0) }, refresh: { Task { await loadDays() } })))
    }

    /// The displayed day for the scrubber: its window, power curve and sun.
    var scrubberDay: RoofScrubber.Day {
        let now = Date()
        let w = day.flatMap { ReplayDays.window(day: $0, now: now) }
        let start = w?.start ?? LocalDay.start(now)
        let next = day.flatMap { ReplayDays.start(of: $0) }.flatMap { Calendar.current.date(byAdding: .day, value: 1, to: $0) }
            ?? start.addingTimeInterval(86_400)
        let sun = model.sunWindow(for: start)
        return RoofScrubber.Day(start: start, end: day == nil ? next : (w?.end ?? next), span: next.timeIntervalSince(start),
                                isToday: day == nil, power: day == nil ? model.todayPower : dayPower, sun: (sun.rise, sun.set))
    }

    /// Start of the displayed day (today when live).
    var dayStart: Date { day.flatMap { ReplayDays.start(of: $0) } ?? LocalDay.start(Date()) }

    /// Shows `d` (nil or today = live today). A past day opens at sunrise, paused.
    func selectDay(_ d: String?) {
        stopPlay()
        let target = d == days.today ? nil : d
        guard target != day || target == nil else { return }
        if let t = target {
            if let c = dayCache.get(t) { curves = c.curves; dayPower = c.power } else { curves = [:]; dayPower = [] }
            day = t
            let start = dayStart
            let rise = model.sunWindow(for: start).rise
            replay = rise > start && rise < start.addingTimeInterval(86_400) ? rise : start.addingTimeInterval(6 * 3600)
        } else {
            if day != nil { curves = [:] }
            day = nil; replay = nil
        }
    }

    /// Plays the displayed day forward: 1× is a whole day in about 60 s. Today stops at "now"
    /// (back to live); a past day stops at its end and stays there.
    func togglePlay() {
        if playing { stopPlay(); return }
        let d = scrubberDay
        let rise = d.sun.rise > d.start ? d.sun.rise : d.start
        if replay == nil || (!d.isToday && (replay ?? d.start) >= d.end.addingTimeInterval(-120)) { replay = rise }
        playing = true
        player = Task { @MainActor in
            let tick = 1.0 / 30
            while !Task.isCancelled, let t = replay {
                try? await Task.sleep(nanoseconds: UInt64(tick * 1e9))
                // Stopped while asleep (another day chosen, back to live, a drag): write nothing,
                // or this last step would put the old day's time back into `replay`.
                guard !Task.isCancelled else { return }
                let next = t.addingTimeInterval(86_400 / 60 * Double(speed) * tick)
                if d.isToday {
                    if next >= Date() { replay = nil; break }
                } else if next >= d.end {
                    replay = d.end.addingTimeInterval(-60); break
                }
                replay = next
            }
            if !Task.isCancelled { playing = false }
        }
    }

    func stopPlay() { player?.cancel(); player = nil; playing = false }

    // MARK: Data

    /// The frame at the displayed time: live values, or today's recorded curves (no simulation).
    func makeFrame() -> RoofFrame {
        let loc = model.location
        if let t = replay ?? (day != nil ? dayStart.addingTimeInterval(12 * 3600) : nil) {
            var f = RoofFrame(time: t, isLive: false)
            for (serial, pts) in curves {
                f.kW[serial] = ReplayCurve.interpolate(pts, at: t)
                f.kWh[serial] = ReplayCurve.integrate(pts, until: t)
                if let c = ReplayCurve.nearestTemp(pts, at: t) { f.tempC[serial] = c }
            }
            finish(&f, loc)
            return f
        }
        let s = model.panelSummary
        var f = RoofFrame(time: Date(), isLive: true)
        for p in s.panels {
            f.kW[p.id] = p.isReporting ? p.inverter.acKW : 0
            f.kWh[p.id] = p.inverter.todayKWh ?? 0
            if let c = p.inverter.heatsinkC { f.tempC[p.id] = c }
        }
        f.gatewayOnline = model.connection == .online
        finish(&f, loc)
        return f
    }

    private func finish(_ f: inout RoofFrame, _ loc: SiteLocation) {
        f.sun = ArrayModel.sun(at: f.time, latitude: loc.latitude, longitude: loc.longitude)
        f.moon = Moon.position(at: f.time, latitude: loc.latitude, longitude: loc.longitude)
        f.moonPhase = Moon.phase(at: f.time)
        f.eclipse = moonSky(f.time).eclipse.flatMap { $0.inProgress(at: f.time) ? $0 : nil }
        if f.night { for k in f.kW.keys { f.kW[k] = 0 } }
        f.totalKW = f.kW.values.reduce(0, +)
        // Inverters do not report at night: no temperature then.
        if f.night { f.tempC = [:] }
        f.thermal = ThermalScale.fit(Array(f.tempC.values))
        let hot = model.hotSpots(f.tempC)
        f.hotspots = hot.hot
        f.unjudged = hot.unjudged
        for o in model.orientations { f.arrayKW[o.array, default: 0] += f.kW[o.serial] ?? 0 }
    }

    /// Every panel's curve over [start, end), fetched concurrently off the main actor.
    func fetchCurves(from start: Date, to end: Date) async -> [String: [APIInverterPoint]] {
        let serials = model.panelSummary.panels.map(\.id)
        let c = model.client()
        return await withTaskGroup(of: (String, [APIInverterPoint]).self) { g in
            for s in serials { g.addTask { (s, (try? await c.inverterHistory(serial: s, from: start, to: end)) ?? []) } }
            var out: [String: [APIInverterPoint]] = [:]
            for await (s, p) in g { out[s] = p }
            return out
        }
    }

    /// Which past days have per-panel data (one hourly median query over the lookback).
    func loadDays() async {
        let now = Date()
        let pts = (try? await model.client().inverterMedian(from: now.addingTimeInterval(-ReplayDays.lookback), to: now,
                                                             step: ReplayDays.probeStep)) ?? []
        days = ReplayDays(timestamps: pts.filter { $0.kW > 0 }.map(\.ts), now: now)
    }

    /// A past day's curves and total power: from the cache, else loaded (the UI stays responsive;
    /// a newer choice of day wins).
    func loadDay(_ d: String) async {
        if let c = dayCache.get(d) { curves = c.curves; dayPower = c.power; return }
        guard let w = ReplayDays.window(day: d, now: Date()) else { return }
        // Until the panel list has arrived (just after launch), wait for it.
        while model.panelSummary.panels.isEmpty {
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            if Task.isCancelled || day != d { return }
        }
        loadingDay = true
        defer { if day == d { loadingDay = false } }
        let client = model.client()
        async let power = (try? await client.power(from: w.start, to: w.end, step: 300)) ?? []
        let c = await fetchCurves(from: w.start, to: w.end)
        let p = await power
        guard !Task.isCancelled, day == d else { return }
        dayCache.put(d, DayData(curves: c, power: p))
        curves = c; dayPower = p
        applyPendingSelect()
    }

    func loadCurves() async {
        guard !model.panelSummary.panels.isEmpty else { return }
        let start = LocalDay.start(Date())
        let result = await fetchCurves(from: start, to: Date().addingTimeInterval(60))
        guard !Task.isCancelled, day == nil else { return }
        curves = result
        if let t = pendingReplay, replay == nil { replay = t; pendingReplay = nil }
        applyPendingSelect()
    }

    func applyPendingSelect() {
        if let label = pendingSelect, let p = model.panelSummary.panels.first(where: { $0.label == label }) {
            model.selectedPanel = p.id; pendingSelect = nil
        }
    }

    /// The moon's day (site time zone) for the displayed time: path, rise / set, next events.
    func moonSky(_ t: Date) -> MoonSky { MoonSky.at(t, model.location, model.siteTimeZone) }

    /// The displayed day's sun path at 13 m (above the horizon), for the dashed gold track.
    func sunTrack() -> [V3] {
        let loc = model.location
        let start = dayStart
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

    func dragGesture(_ size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 3).onChanged { v in
            let last = dragLast ?? v.startLocation
            grab(from: last, to: v.location, size: size)
            dragLast = v.location
        }
        .onEnded { _ in dragLast = nil }
    }

    /// Grab-style turn: the roof under the pointer follows it around the scene centre, so the
    /// feel is the same anywhere on the canvas. Vertical movement tips the view (down = more top-down).
    func grab(from p0: CGPoint, to p1: CGPoint, size: CGSize) {
        if camera.orbit { camera.orbit = false; viewMode = .perspective }
        let cam = camera.target
        let s = min(size.width, size.height) / 21 * cam.zoom
        func ground(_ p: CGPoint) -> (Double, Double) {
            (Double(p.x - size.width / 2) / s, Double(0.53 * size.height - p.y) / (s * max(0.35, sin(cam.pitch))))
        }
        let (x0, y0) = ground(p0), (x1, y1) = ground(p1)
        var dyaw: Double
        if hypot(x0, y0) < 1.5 {
            dyaw = -Double(p1.x - p0.x) * 0.008 * (y0 >= 0 ? 1 : -1)
        } else {
            dyaw = atan2(y1, x1) - atan2(y0, x0)
            while dyaw > .pi { dyaw -= 2 * .pi }
            while dyaw <= -.pi { dyaw += 2 * .pi }
        }
        camera.target.yaw = cam.yaw + dyaw
        camera.target.pitch = min(RoofCamera.pitchRange.upperBound, max(RoofCamera.pitchRange.lowerBound, cam.pitch + Double(p1.y - p0.y) * 0.006))
        kick()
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

    /// Over the roof view, scrolling (mouse wheel or two-finger trackpad) only zooms, about the
    /// view centre, and the page does not scroll with it; elsewhere the page scrolls as usual.
    /// Rotation is by dragging only.
    func installScrollMonitor() {
        guard scrollMonitor == nil else { return }
        scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { e in
            // Hit-test the event itself (hover state can lag when the page moves under the pointer).
            let over: Bool = {
                guard hovering, let f = scrollGate.frame, let h = e.window?.contentView?.bounds.height else { return false }
                return f.contains(CGPoint(x: e.locationInWindow.x, y: h - e.locationInWindow.y))
            }()
            if e.phase.contains(.began) || e.phase.contains(.mayBegin) { scrollGate.ownsGesture = over }
            if !e.momentumPhase.isEmpty { return scrollGate.ownsGesture ? nil : e } // inertia: whoever began it
            guard over else { return e }
            // About 10 % per wheel notch; trackpad deltas are in points, so a smaller factor.
            let k = e.hasPreciseScrollingDeltas ? 0.01 : 0.1
            setZoom(camera.target.zoom * exp(-Double(e.scrollingDeltaY) * k))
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
        if d.object(forKey: "SunPulseRoofThermal") != nil { thermal = d.bool(forKey: "SunPulseRoofThermal") }
        if d.object(forKey: "SunPulseRoofMoon") != nil { showMoon = d.bool(forKey: "SunPulseRoofMoon") }
        if d.object(forKey: "SunPulseRoofDeviceLabels") != nil { deviceLabels = d.bool(forKey: "SunPulseRoofDeviceLabels") }
        // `-SunPulseRoofHoverBox pvs6`: as if the pointer rested on that wall box (screenshots).
        if let k = d.string(forKey: "SunPulseRoofHoverBox"),
           let i = model.roofLayout.map({ RoofGeometry(layout: $0, orientations: model.orientations).boxes })?.firstIndex(where: { $0.kind == k }) {
            hoverBox = i; hoverPinned = true
        }
        // `-SunPulseRoofDaysBack 1` replays yesterday (with `-SunPulseRoofReplay HH:mm`).
        let back = max(0, d.integer(forKey: "SunPulseRoofDaysBack"))
        if back > 0, let past = Calendar.current.date(byAdding: .day, value: -back, to: Date()) { selectDay(LocalDay.string(past)) }
        if let hm = d.string(forKey: "SunPulseRoofReplay") {
            let parts = hm.split(separator: ":").compactMap { Double($0) }
            if parts.count == 2 {
                let t = dayStart.addingTimeInterval(parts[0] * 3600 + parts[1] * 60)
                if day != nil { replay = t } else if t < Date() { if curves.isEmpty { pendingReplay = t } else { replay = t } }
            }
        }
        pendingSelect = d.string(forKey: "SunPulseRoofSelect")
        // `-SunPulseRoofPlayThenToday YES`: play the chosen day, then pick today while playing
        // (the 0.11.13 stale-playhead case), for a screenshot check.
        if d.bool(forKey: "SunPulseRoofPlayThenToday") {
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 3_000_000_000); togglePlay()
                try? await Task.sleep(nanoseconds: 2_000_000_000); selectDay(days.today)
            }
        }
        #endif
    }
}

/// Inspector section for the selected panel: inferred array, probabilities, four figures, today's
/// curve, confirm / move.
struct PanelOrientationSection: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var scheme
    var serial: String
    var panel: PanelInfo?
    var today: [APIInverterPoint] = []
    @State private var askSlot = false

    var body: some View {
        if let o = model.orientations.first(where: { $0.serial == serial }) {
            let conf = model.confidence(o)
            let facing = model.facing(ofArray: o.array)
            let pal = HoloPalette(dark: scheme == .dark)
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    SubCardTitle(text: L("roof.inspector.title"))
                    Spacer()
                    if o.confirmed { OutlineTag(text: L("roof.conf.confirmed"), color: T.export) }
                    else { OutlineTag(text: L("roof.inferred")) }
                }
                HStack(alignment: .firstTextBaseline) {
                    // Arrays of the same orientation cannot be told apart by the sun: show them together.
                    let same = (model.roofLayout?.arrays ?? []).filter { PanelOrientation.Facing(azimuth: $0.azimuth) == facing }.map(\.group)
                    HStack(spacing: 5) {
                        if let facing { Circle().fill(pal.facing(facing)).frame(width: 7, height: 7) }
                        Text(Self.arrayTitle(same.count > 1 && !o.arrayIsConfirmed ? same.joined(separator: " / ") : o.array, facing))
                            .font(.system(size: 13, weight: .semibold))
                    }
                    Spacer()
                    Text("\(Int((conf * 100).rounded()))%").font(T.mono(15, .semibold))
                        .foregroundStyle(pal.confidence(conf, confirmed: o.confirmed))
                }
                VStack(spacing: 5) {
                    ForEach(PanelOrientation.Facing.allCases, id: \.self) { f in
                        let p = o.probability(f)
                        HStack(spacing: 6) {
                            Text(f.title).font(.system(size: 10)).foregroundStyle(T.text2).frame(width: 22, alignment: .leading)
                            GeometryReader { g in
                                ZStack(alignment: .leading) {
                                    Capsule().fill(T.track)
                                    Capsule().fill(pal.facing(f)).frame(width: max(2, g.size.width * p))
                                }
                            }
                            .frame(height: 6)
                            Text("\(Int((p * 100).rounded()))%").font(T.mono(10)).foregroundStyle(T.text2).frame(width: 34, alignment: .trailing)
                        }
                    }
                }
                // Which of the same-facing arrays: only shading clues or the user can tell.
                let same = (model.roofLayout?.arrays ?? []).filter { PanelOrientation.Facing(azimuth: $0.azimuth) == facing }
                if same.count > 1 {
                    HStack(spacing: 6) {
                        Text(L("roof.arrayRow")).font(.system(size: 10.5)).foregroundStyle(T.text2)
                        Spacer()
                        Text(o.arrayIsConfirmed ? o.array + " · " + L("roof.position.confirmed") : L("roof.arrayRow.open"))
                            .font(.system(size: 10.5, weight: .semibold)).foregroundStyle(o.arrayIsConfirmed ? T.export : T.text3)
                    }
                }
                // Position within the facing: same-facing arrays and the order on a slope look alike to the sun.
                HStack(spacing: 6) {
                    Text(L("roof.position")).font(.system(size: 10.5)).foregroundStyle(T.text2)
                    Spacer()
                    Text(o.slotConfirmed ? L("roof.position.confirmed")
                         : o.slotBasis == PanelOrientation.SlotBasis.shadeGeometry ? L("roof.position.shadeGeometry")
                         : o.slotBasis == PanelOrientation.SlotBasis.shading ? L("roof.position.shading") : L("roof.position.placeholder"))
                        .font(.system(size: 10.5, weight: .semibold)).foregroundStyle(o.slotConfirmed ? T.export : T.text3)
                }
                metrics
                if let d = liveHotspot {
                    Label(String(format: L("roof.thermal.hotspot"), panel?.label ?? "", d.fixed(0)), systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: 10.5, weight: .semibold)).foregroundStyle(pal.red)
                }
                if !today.isEmpty { curve(pal) }
                HStack(spacing: 8) {
                    if !o.confirmed, let facing {
                        Button { model.confirmPanel(serial) } label: {
                            Label(String(format: L("roof.confirmIn"), facing.title), systemImage: "checkmark.circle.fill")
                        }
                        .buttonStyle(HoloButtonStyle(primary: true))
                    }
                    Menu {
                        ForEach(model.roofLayout?.arrays.filter { $0.group != o.array } ?? [], id: \.group) { a in
                            let f = PanelOrientation.Facing(azimuth: a.azimuth)
                            Button(Self.arrayTitle(a.group, f) + " · " + "\(Int((f.map { o.probability($0) } ?? 0) * 100))%") {
                                model.movePanel(serial, to: a.group)
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text(L("roof.moveTo"))
                            Image(systemName: "chevron.up.chevron.down").font(.system(size: 8, weight: .semibold))
                        }
                    }
                    .menuStyle(.button).menuIndicator(.hidden)
                    .buttonStyle(HoloButtonStyle(primary: false))
                    .fixedSize()
                }
                // The slot on its own row: only the user can settle it (see `roof.slotOrder`).
                if model.canConfirmSlot(o) {
                    Button { askSlot = true } label: {
                        Label(L("roof.slot.confirm"), systemImage: "mappin.circle.fill")
                    }
                    .buttonStyle(HoloButtonStyle(primary: o.confirmed))
                    .fixedSize()
                } else if o.slotConfirmed {
                    Button { askSlot = true } label: {
                        Label(L("roof.slot.unconfirm"), systemImage: "arrow.uturn.backward.circle")
                    }
                    .buttonStyle(HoloButtonStyle(primary: false))
                    .fixedSize()
                }
                Text(L("roof.slotOrder")).font(.system(size: 9.5)).foregroundStyle(T.text3)
                    .lineSpacing(9.5 * 0.5).fixedSize(horizontal: false, vertical: true)
            }
            .subCard()
            .alert(o.slotConfirmed ? L("roof.slot.unconfirm.title") : L("roof.slot.confirm.title"), isPresented: $askSlot) {
                Button(o.slotConfirmed ? L("roof.slot.unconfirm") : L("roof.slot.confirm")) {
                    model.setSlotConfirmed(serial, !o.slotConfirmed)
                }
                Button(L("roof.slot.cancel"), role: .cancel) {}
            } message: {
                Text(String(format: o.slotConfirmed ? L("roof.slot.unconfirm.message") : L("roof.slot.confirm.message"),
                            panel?.label ?? "", o.array, o.slot))
            }
        }
    }

    /// °C above the same-facing median right now, when this panel is a hot spot.
    var liveHotspot: Double? {
        var temps: [String: Double] = [:]
        for p in model.panelSummary.panels where p.isReporting { if let c = p.inverter.heatsinkC { temps[p.id] = c } }
        return model.hotSpots(temps).hot[serial]
    }

    /// Power, today, peak and temperature (heat-sink of the microinverter).
    var metrics: some View {
        let peak = today.max(by: { $0.kW < $1.kW }).flatMap { $0.kW > 0 ? $0 : nil }
        let inv = panel?.inverter
        return Grid(horizontalSpacing: 6, verticalSpacing: 6) {
            GridRow {
                tile(L("roof.metric.power"), panel.map { $0.wattsText } ?? "—", "W", T.solar)
                tile(L("roof.metric.today"), inv?.todayKWh.map { $0.fixed(2) } ?? "—", "kWh", T.export)
            }
            GridRow {
                tile(L("roof.metric.peak"), peak.map { Clock.hm($0.date) } ?? "—", peak.map { (($0.kW * 1000).fixed(0)) + " W" } ?? "", T.text)
                tile(L("roof.metric.temp"), inv?.heatsinkC.map { $0.fixed(0) } ?? "—", "°C", T.text)
            }
        }
    }

    func tile(_ label: String, _ value: String, _ unit: String, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label).font(.system(size: 9.5)).foregroundStyle(T.text3)
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(value).font(T.mono(14, .semibold)).foregroundStyle(color)
                Text(unit).font(T.mono(9)).foregroundStyle(T.text3)
            }
            .lineLimit(1).minimumScaleFactor(0.8)
        }
        .padding(.horizontal, 9).padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(T.track))
    }

    /// Today's power as a small area curve over the whole day.
    func curve(_ pal: HoloPalette) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(L("roof.metric.curve")).font(.system(size: 9.5)).foregroundStyle(T.text3)
            GeometryReader { g in
                let start = LocalDay.start(Date()).timeIntervalSinceReferenceDate
                let dayLength = LocalDay.end(Date()).timeIntervalSinceReferenceDate - start
                let top = max(0.05, today.map(\.kW).max() ?? 0)
                let pts = today.map { CGPoint(x: g.size.width * ($0.date.timeIntervalSinceReferenceDate - start) / dayLength,
                                               y: g.size.height * (1 - $0.kW / top)) }
                let line = Path { p in p.addLines(pts) }
                let area = Path { p in
                    guard let f = pts.first, let l = pts.last else { return }
                    p.move(to: CGPoint(x: f.x, y: g.size.height)); p.addLines(pts); p.addLine(to: CGPoint(x: l.x, y: g.size.height))
                }
                area.fill(LinearGradient(colors: [T.solar.opacity(0.35), T.solar.opacity(0)], startPoint: .top, endPoint: .bottom))
                line.stroke(T.solar, lineWidth: 1.3)
                // Heat-sink temperature on its own (right) scale.
                let temps = today.compactMap { p in p.heatsinkC.map { (p.date, $0) } }
                if let lo = temps.map(\.1).min(), let hi = temps.map(\.1).max() {
                    let span = max(4, hi - lo)
                    let tl = Path { p in
                        p.addLines(temps.map { CGPoint(x: g.size.width * ($0.0.timeIntervalSinceReferenceDate - start) / dayLength,
                                                       y: g.size.height * (1 - ($0.1 - lo) / span)) })
                    }
                    tl.stroke(Self.tempColor, style: StrokeStyle(lineWidth: 1.1, dash: [3, 2]))
                    VStack(alignment: .trailing) {
                        Text("\(Int((lo + span).rounded()))°"); Spacer(); Text("\(Int(lo.rounded()))°")
                    }
                    .font(T.mono(8)).foregroundStyle(Self.tempColor)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
                    .offset(x: 16)
                }
                Rectangle().fill(T.stroke).frame(height: 0.5).offset(y: g.size.height - 0.5)
            }
            .frame(height: 46)
            .padding(.trailing, 18)
            HStack(spacing: 10) {
                Label("W", systemImage: "line.diagonal").foregroundStyle(T.solar)
                Label("°C", systemImage: "line.diagonal").foregroundStyle(Self.tempColor)
            }
            .font(.system(size: 9))
        }
    }

    static func arrayTitle(_ array: String, _ f: PanelOrientation.Facing?) -> String {
        array + (f.map { " · " + $0.title } ?? "")
    }

    static let tempColor = Color(red: 0.93, green: 0.41, blue: 0.15)
}

extension View {
    /// Overlay plate on the roof view: the card's colours (translucent), a hairline border and the card's inner radius.
    func glassPlate() -> some View {
        // A tinted plate rather than a live blur: a material over the animated layer would be
        // re-blurred every frame.
        background(RoundedRectangle(cornerRadius: T.innerRadius, style: .continuous).fill(T.bgBottom.opacity(0.72)))
            .background(RoundedRectangle(cornerRadius: T.innerRadius, style: .continuous).fill(T.cardTint))
            .overlay(RoundedRectangle(cornerRadius: T.innerRadius, style: .continuous).strokeBorder(T.stroke, lineWidth: 0.5))
            .padding(10)
    }
}

final class ScrollGate {
    /// The current trackpad scroll began over the roof view (its momentum is ours too).
    var ownsGesture = false
    /// The roof view's frame in window coordinates.
    var frame: CGRect?
}

/// Reports whether the hosting window is visible on screen (occlusion state, app hidden).
struct WindowVisibility: NSViewRepresentable {
    @Binding var visible: Bool

    final class Probe: NSView {
        var onChange: ((Bool) -> Void)?
        private var tokens: [NSObjectProtocol] = []
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            tokens.forEach(NotificationCenter.default.removeObserver)
            tokens = []
            guard let window else { return }
            let nc = NotificationCenter.default
            let update: (Notification) -> Void = { [weak self] _ in self?.report() }
            tokens.append(nc.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main, using: update))
            tokens.append(nc.addObserver(forName: NSApplication.didHideNotification, object: nil, queue: .main, using: update))
            tokens.append(nc.addObserver(forName: NSApplication.didUnhideNotification, object: nil, queue: .main, using: update))
            report()
        }
        func report() {
            let v = (window?.occlusionState.contains(.visible) ?? false) && !NSApp.isHidden
            onChange?(v)
        }
        deinit { tokens.forEach(NotificationCenter.default.removeObserver) }
    }

    func makeNSView(context: Context) -> Probe {
        let v = Probe()
        v.onChange = { visible in DispatchQueue.main.async { if self.visible != visible { self.visible = visible } } }
        return v
    }
    func updateNSView(_ nsView: Probe, context: Context) {}
}
