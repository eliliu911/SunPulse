import SwiftUI
import SunPulseKit

// The moon on the roof hologram: its path for the day, its position drawn with the right phase,
// and the side card with rise / set / transit, phase and the next eclipse. All computed locally
// (SunPulseKit.Moon) from the site's location and time zone.

extension HoloPalette {
    /// Cool silver-blue, apart from the sun's gold.
    var moon: Color { dark ? hex(0xC9D7F2) : hex(0x5C6F99) }
    /// The lit part of the disc (bright in both appearances) and the unlit part.
    var moonLit: Color { dark ? hex(0xE6EDFB) : hex(0xFFFFFF) }
    var moonShade: Color { dark ? hex(0x2A3550, 0.85) : hex(0x8E9BB8, 0.9) }
    /// Copper of a moon in the umbra.
    var eclipse: Color { dark ? hex(0xE0794A) : hex(0xB4532A) }
}

/// What the hologram and the side card need about the moon on a given day, cached.
struct MoonSky {
    var day: Moon.Day
    var nextFull: Date
    var nextNew: Date
    var age: Double
    var eclipse: Moon.Eclipse?
    /// The moon's altitude at the site at greatest eclipse (above 0: visible from here).
    var eclipseAltitude: Double?

    private struct Events { var full, new: Date; var age: Double; var eclipse: Moon.Eclipse?; var eclipseAltitude: Double? }
    @MainActor private static var days: [String: Moon.Day] = [:]
    @MainActor private static var events: [String: Events] = [:]

    /// The day of `time` (site time zone) and the next events after `time` (recomputed every 10 minutes).
    @MainActor static func at(_ time: Date, _ loc: SiteLocation, _ tz: TimeZone) -> MoonSky {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = tz
        let start = cal.startOfDay(for: time)
        let place = "\(loc.latitude),\(loc.longitude),\(tz.identifier)"
        let dk = "\(start.timeIntervalSince1970)|" + place
        let day = days[dk] ?? {
            let d = Moon.day(for: time, latitude: loc.latitude, longitude: loc.longitude, timeZone: tz)
            if days.count > 8 { days.removeAll() }
            days[dk] = d
            return d
        }()
        let bucket = (time.timeIntervalSince1970 / 600).rounded(.down) * 600
        let ek = "\(bucket)|" + place
        let ev = events[ek] ?? {
            let t = Date(timeIntervalSince1970: bucket)
            let e = Moon.nextEclipse(after: t)
            let v = Events(full: Moon.next(.full, after: t), new: Moon.next(.new, after: t), age: Moon.age(at: t), eclipse: e,
                           eclipseAltitude: e.map { Moon.position(at: $0.greatest, latitude: loc.latitude, longitude: loc.longitude).altitude })
            if events.count > 16 { events.removeAll() }
            events[ek] = v
            return v
        }()
        return MoonSky(day: day, nextFull: ev.full, nextNew: ev.new, age: ev.age + time.timeIntervalSince(Date(timeIntervalSince1970: bucket)) / 86_400,
                       eclipse: ev.eclipse, eclipseAltitude: ev.eclipseAltitude)
    }

    /// The path in hologram space (13 m sphere like the sun's), split where it dips below the horizon.
    var track: [[V3]] {
        var out: [[V3]] = [], cur: [V3] = []
        for s in day.track {
            if s.altitude > -0.5 {
                cur.append(RoofRenderer.sky(elevation: max(0, s.altitude), azimuth: s.azimuth))
            } else if !cur.isEmpty { out.append(cur); cur = [] }
        }
        if !cur.isEmpty { out.append(cur) }
        return out.filter { $0.count > 1 }
    }
}

extension RoofRenderer {
    static func sky(elevation: Double, azimuth: Double) -> V3 {
        let el = elevation * .pi / 180, az = azimuth * .pi / 180
        return V3(x: 13 * cos(el) * sin(az), y: 13 * cos(el) * cos(az), z: 13 * sin(el))
    }

    /// Moon path and the moon itself: leading at night, faint by day; copper while eclipsed.
    func drawMoon(_ ctx: inout GraphicsContext) {
        guard showMoon else { return }
        let night = frame.night
        for seg in moonTrack {
            ctx.stroke(polyline(seg), with: .color(pal.moon.opacity(night ? 0.6 : 0.3)),
                       style: StrokeStyle(lineWidth: night ? 1.2 : 0.9, lineCap: .round, dash: [7, 4]))
        }
        guard let m = frame.moon, m.altitude > -0.5 else { return }
        let az = m.azimuth * .pi / 180
        let c = p(Self.sky(elevation: max(0, m.altitude), azimuth: m.azimuth))
        if night {
            var g = Path(); g.move(to: p(V3(x: 0, y: 0, z: 0))); g.addLine(to: p(V3(x: Self.R * sin(az), y: Self.R * cos(az), z: 0)))
            ctx.stroke(g, with: .color(pal.moon.opacity(0.55)), lineWidth: 1.2)
            for (r, a) in [(24.0, 0.08), (16.0, 0.14)] {
                ctx.fill(Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r)), with: .color(pal.moon.opacity(a)))
            }
        }
        let r = night ? 11.0 : 8.0
        let eclipsed = frame.eclipse.map { e in
            guard let u1 = e.u1, let u4 = e.u4 else { return false }
            return frame.time >= u1 && frame.time <= u4
        } ?? false
        ctx.opacity = night ? 1 : 0.6
        ctx.fill(Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r)), with: .color(pal.moonShade))
        if let ph = frame.moonPhase {
            ctx.fill(MoonGlyph.lit(center: c, radius: r, illumination: ph.illumination, brightLimb: m.brightLimb),
                     with: .color(eclipsed ? pal.eclipse : pal.moonLit))
        }
        ctx.stroke(Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r)), with: .color(pal.moon.opacity(0.7)), lineWidth: 0.8)
        if frame.eclipse != nil {
            ctx.stroke(Path(ellipseIn: CGRect(x: c.x - r - 3, y: c.y - r - 3, width: 2 * r + 6, height: 2 * r + 6)),
                       with: .color(pal.eclipse.opacity(0.9)), style: StrokeStyle(lineWidth: 1.2, dash: [2, 2]))
        }
        ctx.opacity = 1
    }
}

/// The lit part of the moon's disc for a phase, with the bright limb turned as the observer sees it.
enum MoonGlyph {
    /// `brightLimb`: degrees counter-clockwise from up (toward the zenith).
    static func lit(center c: CGPoint, radius r: Double, illumination k: Double, brightLimb: Double) -> Path {
        let e = r * (1 - 2 * min(1, max(0, k)))
        let th = brightLimb * .pi / 180
        let rho = atan2(-cos(th), -sin(th))
        func pt(_ x: Double, _ y: Double) -> CGPoint {
            CGPoint(x: c.x + x * cos(rho) - y * sin(rho), y: c.y + x * sin(rho) + y * cos(rho))
        }
        var path = Path()
        let n = 24
        for i in 0...n { // lit limb, top → bottom through the lit side
            let a = (-90 + 180 * Double(i) / Double(n)) * .pi / 180
            let q = pt(r * cos(a), r * sin(a))
            if i == 0 { path.move(to: q) } else { path.addLine(to: q) }
        }
        for i in 0...n { // terminator back up
            let a = (90 - 180 * Double(i) / Double(n)) * .pi / 180
            path.addLine(to: pt(e * cos(a), r * sin(a)))
        }
        path.closeSubpath()
        return path
    }
}

/// A small moon for the side card, the phase drawn as seen from the northern / southern sky.
struct MoonDisc: View {
    var illumination: Double
    var brightLimb: Double
    var eclipsed = false
    var size: CGFloat = 26
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        let pal = HoloPalette(dark: scheme == .dark)
        Canvas { ctx, s in
            let c = CGPoint(x: s.width / 2, y: s.height / 2), r = min(s.width, s.height) / 2 - 1
            ctx.fill(Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r)), with: .color(pal.moonShade))
            ctx.fill(MoonGlyph.lit(center: c, radius: r, illumination: illumination, brightLimb: brightLimb),
                     with: .color(eclipsed ? pal.eclipse : pal.moonLit))
            ctx.stroke(Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r)), with: .color(pal.moon.opacity(0.7)), lineWidth: 0.8)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

extension Moon.PhaseName {
    var title: String { LD("roof.moon.phase." + rawValue) }
}

extension Moon.Eclipse.Kind {
    var title: String { LD("roof.moon.eclipse." + rawValue) }
}

/// "月轨" switch next to the thermal one: glass capsule with a native mini switch.
struct MoonToggle: View {
    @Binding var on: Bool
    var compact = false
    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "moon.stars").font(.system(size: 11, weight: .semibold))
                .foregroundStyle(on ? T.text : T.text2)
            if !compact { Text(L("roof.moon")).font(.system(size: 11, weight: .medium)).foregroundStyle(T.text) }
            Toggle("", isOn: $on).labelsHidden().toggleStyle(.switch).controlSize(.mini)
        }
        .padding(.leading, 10).padding(.trailing, 6).frame(height: 28)
        .glass(in: Capsule())
        .help(L("roof.moon.help"))
        .accessibilityLabel(L("roof.moon"))
        .accessibilityValue(on ? Text(L("a11y.on")) : Text(L("a11y.off")))
        .fixedSize()
    }
}

/// Side card: phase, rise / transit / set, where the moon is now, next full / new moon, eclipse.
struct MoonCard: View {
    var frame: RoofFrame
    var sky: MoonSky
    var timeZone: TimeZone

    private func hm(_ d: Date) -> String { RoofHologramCard.hm(d, timeZone) }
    private func dayTime(_ d: Date) -> String {
        let f = DateFormatter()
        f.locale = uiLocale; f.timeZone = timeZone
        f.setLocalizedDateFormatFromTemplate("MMMdHHmm")
        return f.string(from: d)
    }

    var body: some View {
        let ph = frame.moonPhase
        let m = frame.moon
        CollapsibleSubCard(id: "moon", title: L("roof.moon.title"),
                           summary: ph.map { $0.name.title + " " + "\(Int(($0.illumination * 100).rounded()))%" }, spacing: 9) {
            if let e = frame.eclipse {
                Text(L("roof.moon.eclipse.now") + " · " + e.kind.title)
                    .font(.system(size: 9.5, weight: .bold)).foregroundStyle(.white)
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Capsule().fill(T.alert))
            }
        } content: {
            if let ph, let m {
                HStack(spacing: 10) {
                    MoonDisc(illumination: ph.illumination, brightLimb: m.brightLimb, eclipsed: frame.eclipse != nil)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(ph.name.title).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(T.text)
                        Text(String(format: L("roof.moon.illum"), Int((ph.illumination * 100).rounded()), sky.age.fixed(1)))
                            .font(T.mono(9.5)).foregroundStyle(T.text2)
                    }
                }
                Text(m.altitude > -0.5
                     ? String(format: L("roof.moon.position"), Int(m.azimuth.rounded()), Int(m.altitude.rounded()))
                     : L("roof.moon.below"))
                    .font(T.mono(10)).foregroundStyle(m.altitude > -0.5 ? T.text : T.text3)
            }
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 4) {
                row(L("roof.moon.rise"), sky.day.rise.map(hm) ?? L("roof.moon.noRise"))
                row(L("roof.moon.transit"), transitText)
                row(L("roof.moon.set"), sky.day.set.map(hm) ?? L("roof.moon.noSet"))
                Rectangle().fill(T.stroke).frame(height: 0.5).gridCellUnsizedAxes(.horizontal)
                row(L("roof.moon.nextFull"), dayTime(sky.nextFull))
                row(L("roof.moon.nextNew"), dayTime(sky.nextNew))
            }
            .font(T.mono(10)).monospacedDigit()
            if let e = sky.eclipse {
                Rectangle().fill(T.stroke).frame(height: 0.5)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Image(systemName: "moon.circle.fill").foregroundStyle(frame.eclipse != nil ? T.alert : T.text2)
                        Text(String(format: L("roof.moon.eclipse.next"), e.kind.title)).font(.system(size: 11, weight: .semibold))
                    }
                    Text(String(format: L("roof.moon.eclipse.span"), dayTime(e.p1), hm(e.p4))).font(T.mono(9.5)).foregroundStyle(T.text2)
                    if let u2 = e.u2, let u3 = e.u3 {
                        Text(String(format: L("roof.moon.eclipse.totality"), hm(u2), hm(u3))).font(T.mono(9.5)).foregroundStyle(T.text2)
                    } else if let u1 = e.u1, let u4 = e.u4 {
                        Text(String(format: L("roof.moon.eclipse.partial.span"), hm(u1), hm(u4))).font(T.mono(9.5)).foregroundStyle(T.text2)
                    }
                    Text(String(format: L("roof.moon.eclipse.greatest"), hm(e.greatest)) + " · "
                         + ((sky.eclipseAltitude ?? -1) > 0 ? L("roof.moon.eclipse.visible") : L("roof.moon.eclipse.notVisible")))
                        .font(T.mono(9.5)).foregroundStyle(T.text2)
                }
            }
            Text(L("roof.moon.note")).font(.system(size: 9.5)).foregroundStyle(T.text3)
                .lineSpacing(9.5 * 0.5).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var transitText: String {
        guard let t = sky.day.transit else { return L("roof.moon.noTransit") }
        guard let h = sky.day.transitAltitude else { return hm(t) }
        return hm(t) + "  " + String(format: L("roof.moon.alt"), Int(h.rounded()))
    }

    @ViewBuilder func row(_ k: String, _ v: String) -> some View {
        GridRow {
            Text(k).font(.system(size: 10)).foregroundStyle(T.text2)
            Text(v).foregroundStyle(T.text)
        }
    }
}

/// "设备说明" switch next to the moon one: on = the wall equipment cards always show; off = a
/// box's card shows only while the pointer is on that box.
struct DeviceLabelsToggle: View {
    @Binding var on: Bool
    var compact = false
    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "text.bubble").font(.system(size: 11, weight: .semibold))
                .foregroundStyle(on ? T.text : T.text2)
            if !compact { Text(L("roof.deviceLabels")).font(.system(size: 11, weight: .medium)).foregroundStyle(T.text) }
            Toggle("", isOn: $on).labelsHidden().toggleStyle(.switch).controlSize(.mini)
        }
        .padding(.leading, 10).padding(.trailing, 6).frame(height: 28)
        .glass(in: Capsule())
        .help(L("roof.deviceLabels.help"))
        .accessibilityLabel(L("roof.deviceLabels"))
        .accessibilityValue(on ? Text(L("a11y.on")) : Text(L("a11y.off")))
        .fixedSize()
    }
}
