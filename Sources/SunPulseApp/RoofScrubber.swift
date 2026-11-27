import SwiftUI
import SunPulseClient
import SunPulseKit

/// Time scrubber under the roof view: today's total power as an area, night bands, sunrise /
/// sunset, hour ticks, a playhead with a reading bubble, hover read-out (click to jump), play
/// controls and keyboard steps. Drawn only when something changes — no timeline of its own.
struct RoofScrubber: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @Binding var replay: Date?
    var playing: Bool
    @Binding var speed: Int
    var togglePlay: () -> Void
    var stopPlay: () -> Void
    /// The displayed day: today (can be live) or a replayed past day.
    var day: Day
    /// "实时": back to live today.
    var backToLive: () -> Void
    /// The day control (‹ date ›), drawn first in the bar.
    var dayPicker: AnyView

    struct Day {
        var start: Date
        /// Today: next midnight (the axis end); a past day: its end.
        var end: Date
        /// Seconds the track spans (23 / 24 / 25 hours).
        var span: TimeInterval
        var isToday: Bool
        var power: [APIPowerPoint]
        var sun: (rise: Date, set: Date)
    }

    @State private var hover: CGFloat?
    @State private var dragging = false
    @FocusState private var focused: Bool

    static let trackHeight: CGFloat = 44
    static let bubbleHeight: CGFloat = 22
    static let axisHeight: CGFloat = 18

    var body: some View {
        let tz = model.siteTimeZone
        let start = day.start, span = day.span
        // A past day has no "now": its whole day is in the past.
        let now = day.isToday ? Date() : day.end
        let end = start.addingTimeInterval(span)
        HStack(alignment: .center, spacing: 12) {
            dayPicker
            controls
            GeometryReader { g in
                let w = g.size.width
                // In the track's own coordinates, clamped to it.
                let scale = TimelineScale(start: start, span: span, width: Double(w))
                let x = { (d: Date) -> CGFloat in CGFloat(scale.x(d)) }
                let time = { (px: CGFloat) -> Date in scale.time(Double(px)) }
                let head = replay.flatMap { scale.contains($0) ? $0 : nil } ?? (day.isToday ? now : start)
                ZStack(alignment: .topLeading) {
                    track(w: w, start: start, end: end, now: now, head: head, tz: tz)
                        .frame(width: w, height: Self.trackHeight)
                        .offset(y: Self.bubbleHeight + 4)
                    axis(w: w, start: start, span: span, tz: tz)
                        .frame(width: w, height: Self.axisHeight)
                        .offset(y: Self.bubbleHeight + 4 + Self.trackHeight + 2)
                    // Hover guide: read-out only; the playhead stays put.
                    if let h = hover, !dragging {
                        let t = time(h)
                        Rectangle().fill(T.text3.opacity(0.6)).frame(width: 1, height: Self.trackHeight)
                            .offset(x: h - 0.5, y: Self.bubbleHeight + 4)
                        bubble(String(format: L("roof.scrub.hover"), Self.hm(t, tz), kW(at: t).fixed(2), sunElevation(t).fixed(0)), muted: true)
                            .fixedSize()
                            .position(x: clamp(h, w, 70), y: Self.bubbleHeight / 2)
                    }
                    // Playhead.
                    let hx = x(head)
                    playhead().offset(x: hx - 6, y: Self.bubbleHeight - 2)
                    if hover == nil || dragging {
                        bubble(Self.hm(head, tz) + " · " + kW(at: head).fixed(2) + " kW", muted: false)
                            .fixedSize()
                            .position(x: clamp(hx, w, 54), y: Self.bubbleHeight / 2)
                    }
                }
                .frame(width: w, height: Self.bubbleHeight + 4 + Self.trackHeight + 2 + Self.axisHeight, alignment: .topLeading)
                .contentShape(Rectangle())
                .onContinuousHover { phase in
                    switch phase {
                    case .active(let p): hover = p.x
                    case .ended: hover = nil
                    }
                }
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { v in
                        if v.translation.width != 0 || v.translation.height != 0 { dragging = true }
                        if dragging { stopPlay(); jump(to: time(v.location.x), now: now) }
                    }
                    .onEnded { v in
                        if !dragging { stopPlay(); jump(to: time(v.location.x), now: now) } // a click jumps
                        dragging = false; focused = true
                    })
            }
            .frame(height: Self.bubbleHeight + 4 + Self.trackHeight + 2 + Self.axisHeight)
            status(tz)
        }
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onKeyPress(.space) { togglePlay(); return .handled }
        .onKeyPress(keys: [.leftArrow, .rightArrow]) { press in
            let step: TimeInterval = press.modifiers.contains(.shift) ? 3600 : 300
            self.step(press.key == .leftArrow ? -step : step)
            return .handled
        }
    }

    // MARK: Parts

    var controls: some View {
        GlassGroup(spacing: 6) { HStack(spacing: 6) {
            Button { step(-900) } label: { Image(systemName: "gobackward.15") }
                .transportButton(tint: T.solar, prominent: false).help(L("roof.scrub.back"))
            Button { togglePlay() } label: {
                Image(systemName: playing ? "pause.fill" : "play.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .frame(width: 20, height: 20)
            }
            .transportButton(tint: T.solar).help(playing ? L("roof.pause") : L("roof.play"))
            Button { step(900) } label: { Image(systemName: "goforward.15") }
                .transportButton(tint: T.solar, prominent: false).help(L("roof.scrub.forward"))
            Picker("", selection: $speed) {
                ForEach([1, 4, 16], id: \.self) { Text("\($0)×").tag($0) }
            }
            .pickerStyle(.segmented).labelsHidden().fixedSize().controlSize(.small)
            .help(L("roof.scrub.speed"))
        } }
    }

    func status(_ tz: TimeZone) -> some View {
        HStack(spacing: 8) {
            if let r = replay.flatMap({ $0 >= day.start && $0 <= day.end ? $0 : nil }) ?? (day.isToday ? nil : day.start) {
                Text(String(format: L("roof.scrub.review"), Self.hm(r, tz))).font(T.mono(11, .medium)).foregroundStyle(T.text)
                Button(L("roof.scrub.backToLive")) { stopPlay(); backToLive() }.nativeButton().controlSize(.small)
            } else {
                HStack(spacing: 4) {
                    Circle().fill(T.export).frame(width: 6, height: 6)
                    Text(L("roof.live")).font(T.mono(11, .medium)).foregroundStyle(T.export)
                }
            }
        }
        .frame(minWidth: 150, alignment: .trailing)
    }

    func bubble(_ text: String, muted: Bool) -> some View {
        Text(text).font(T.mono(10, .medium)).foregroundStyle(muted ? T.text2 : T.text)
            .padding(.horizontal, 7).padding(.vertical, 3)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(.ultraThinMaterial))
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(T.cardTint))
            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(T.stroke, lineWidth: 0.5))
    }

    func playhead() -> some View {
        let col = HoloPalette(dark: scheme == .dark).goldBright
        return VStack(spacing: 0) {
            Circle().fill(col).frame(width: 8, height: 8)
                .shadow(color: col.opacity(0.8), radius: reduceMotion ? 0 : 4)
            Rectangle().fill(col).frame(width: 1.5, height: Self.trackHeight + 2)
        }
        .frame(width: 12)
        .allowsHitTesting(false)
    }

    /// Area of today's total power: bright up to the playhead, dim (dashed edge) after it;
    /// night bands, sunrise / sunset with their times, and the "now" marker.
    func track(w: CGFloat, start: Date, end: Date, now: Date, head: Date, tz: TimeZone) -> some View {
        let pal = HoloPalette(dark: scheme == .dark)
        let points = day.power.filter { $0.date >= start && $0.date <= end }
        let peak = max(0.5, points.map(\.pvKW).max() ?? 0)
        let sun = day.sun, span = day.span, isToday = day.isToday
        return Canvas { ctx, size in
            let h = size.height
            func px(_ d: Date) -> CGFloat { CGFloat(d.timeIntervalSince(start) / span) * size.width }
            // Track background and night (sunset → sunrise).
            let shape = Path(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: T.innerRadius)
            ctx.fill(shape, with: .color(T.stroke.opacity(0.5)))
            ctx.clip(to: shape)
            if sun.rise > start { ctx.fill(Path(CGRect(x: 0, y: 0, width: px(sun.rise), height: h)), with: .color(.black.opacity(pal.dark ? 0.14 : 0.05))) }
            if sun.set < end { ctx.fill(Path(CGRect(x: px(sun.set), y: 0, width: size.width - px(sun.set), height: h)), with: .color(.black.opacity(pal.dark ? 0.14 : 0.05))) }
            // Power area, split into runs at gaps (no line across missing data).
            var runs: [[APIPowerPoint]] = [[]]
            for p in points {
                if let last = runs[runs.count - 1].last, p.ts - last.ts > 900 { runs.append([]) }
                runs[runs.count - 1].append(p)
            }
            let gradient = Gradient(colors: [pal.cyan.opacity(0.55), pal.gold.opacity(0.85)])
            let headX = px(head)
            for run in runs where run.count > 1 {
                var area = Path(), line = Path()
                area.move(to: CGPoint(x: px(run[0].date), y: h))
                for (i, p) in run.enumerated() {
                    let pt = CGPoint(x: px(p.date), y: h - 3 - CGFloat(p.pvKW / peak) * (h - 8))
                    area.addLine(to: pt)
                    if i == 0 { line.move(to: pt) } else { line.addLine(to: pt) }
                }
                area.addLine(to: CGPoint(x: px(run[run.count - 1].date), y: h)); area.closeSubpath()
                // Played: bright.
                var played = ctx
                played.clip(to: Path(CGRect(x: 0, y: 0, width: headX, height: h)))
                played.fill(area, with: .linearGradient(gradient, startPoint: CGPoint(x: 0, y: h), endPoint: CGPoint(x: 0, y: 0)))
                played.stroke(line, with: .color(pal.goldBright), lineWidth: 1.2)
                // After the playhead: dim, dashed edge.
                var later = ctx
                later.clip(to: Path(CGRect(x: headX, y: 0, width: max(0, size.width - headX), height: h)))
                later.fill(area, with: .color(T.text3.opacity(0.14)))
                later.stroke(line, with: .color(T.text3.opacity(0.7)), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
            }
            // Future (after now): dashed baseline only.
            if isToday {
            var future = Path(); future.move(to: CGPoint(x: px(now), y: h - 2)); future.addLine(to: CGPoint(x: size.width, y: h - 2))
            ctx.stroke(future, with: .color(T.text3.opacity(0.5)), style: StrokeStyle(lineWidth: 1, dash: [2, 4]))
            }
            // Sunrise / sunset: lines with icon and time, kept inside the track.
            for (d, icon, leading) in [(sun.rise, "sunrise.fill", true), (sun.set, "sunset.fill", false)] where d > start && d < end {
                let sx = px(d)
                var l = Path(); l.move(to: CGPoint(x: sx, y: 0)); l.addLine(to: CGPoint(x: sx, y: h))
                ctx.stroke(l, with: .color(pal.gold.opacity(0.55)), lineWidth: 1)
                let label = Text("\(Image(systemName: icon)) \(Self.hm(d, tz))").font(T.mono(9)).foregroundColor(pal.gold)
                ctx.draw(label, at: CGPoint(x: sx + (leading ? -4 : 4), y: 3), anchor: leading ? .topTrailing : .topLeading)
            }
            // Now marker: a small green triangle on the top edge (today only).
            guard isToday else { return }
            let nx = px(now)
            var tri = Path()
            tri.move(to: CGPoint(x: nx - 4, y: 0)); tri.addLine(to: CGPoint(x: nx + 4, y: 0)); tri.addLine(to: CGPoint(x: nx, y: 6)); tri.closeSubpath()
            ctx.fill(tri, with: .color(T.export))
        }
    }

    func axis(w: CGFloat, start: Date, span: TimeInterval, tz: TimeZone) -> some View {
        Canvas { ctx, size in
            for hr in 0...24 {
                let x = CGFloat(Double(hr) * 3600 / span) * size.width
                let major = hr % 3 == 0
                var p = Path(); p.move(to: CGPoint(x: x, y: 0)); p.addLine(to: CGPoint(x: x, y: major ? 5 : 3))
                ctx.stroke(p, with: .color(T.text3.opacity(major ? 0.9 : 0.5)), lineWidth: 1)
                if major && hr < 24 {
                    ctx.draw(Text(String(format: "%02d:00", hr)).font(T.mono(9)).foregroundColor(T.text3),
                             at: CGPoint(x: x, y: 6), anchor: hr == 0 ? .topLeading : .top)
                }
            }
        }
    }

    // MARK: Helpers

    func clamp(_ x: CGFloat, _ w: CGFloat, _ half: CGFloat) -> CGFloat { min(max(x, half), max(half, w - half)) }

    func jump(to t: Date, now: Date) {
        if day.isToday {
            replay = t >= now.addingTimeInterval(-90) ? nil : max(day.start, t)
        } else {
            replay = min(max(day.start, t), day.end.addingTimeInterval(-60)) // a past day never turns live
        }
    }

    func step(_ s: TimeInterval) {
        stopPlay()
        let now = day.isToday ? Date() : day.end
        jump(to: (replay ?? (day.isToday ? now : day.start)).addingTimeInterval(s), now: now)
    }

    func kW(at t: Date) -> Double {
        let pts = day.power
        let ts = Int64(t.timeIntervalSince1970)
        guard let i = pts.firstIndex(where: { $0.ts >= ts }) else {
            return replay == nil ? (model.live?.pvKW ?? pts.last?.pvKW ?? 0) : 0
        }
        if i == 0 { return pts[0].ts - ts < 600 ? pts[0].pvKW : 0 }
        let a = pts[i - 1], b = pts[i]
        guard b.ts - a.ts <= 900 else { return 0 }
        return max(0, a.pvKW + (b.pvKW - a.pvKW) * Double(ts - a.ts) / Double(max(1, b.ts - a.ts)))
    }

    func sunElevation(_ t: Date) -> Double {
        let loc = model.location
        return ArrayModel.sun(at: t, latitude: loc.latitude, longitude: loc.longitude).elevation
    }

    static func hm(_ d: Date, _ tz: TimeZone) -> String { RoofHologramCard.hm(d, tz) }
}
