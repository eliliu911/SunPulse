import AppKit
import SwiftUI
import SunPulseClient

/// SunPulse v3 design system. Colours adapt to dark/light through dynamic NSColors.
enum T {
    static func dyn(_ dark: UInt32, _ light: UInt32, _ alphaDark: CGFloat = 1, _ alphaLight: CGFloat = 1) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return NSColor(hex: isDark ? dark : light, alpha: isDark ? alphaDark : alphaLight)
        })
    }

    // Accents
    static let solar = dyn(0xF5B841, 0xD98E0B)
    static let solarBright = dyn(0xFFE08A, 0xF2B233)
    static let moon = dyn(0x9FB4FF, 0x5A6FD0)
    static let importC = dyn(0xA084FF, 0x7454EE)
    static let export = dyn(0x35D99A, 0x0FA56A)
    static let home = dyn(0x4EA8FF, 0x2479DC)
    static let alert = dyn(0xFF5D6C, 0xE0384B)
    static let warn = dyn(0xFFB347, 0xD97F06)
    static let idle = dyn(0x5B6680, 0x9AA3B8)
    /// Gray-blue for sleeping panels (normal at night, not an error).
    static let sleep = dyn(0x7F93BF, 0x6F83B0)

    // Text
    static let text = dyn(0xE7ECF6, 0x161C2B)
    static let text2 = dyn(0x97A2BB, 0x56607A)
    static let text3 = dyn(0x5B6680, 0x8A93A8)

    // Surfaces
    static let bgTop = dyn(0x05070C, 0xE9EDF5)
    static let bgBottom = dyn(0x0A0E17, 0xE2E7F0)
    static let stroke = dyn(0x8CA5DC, 0x1E2846, 0.12, 0.10)
    /// Sidebar: a little deeper than the content background, over material.
    /// Corner radius for plates and tracks inside a card.
    static let innerRadius: CGFloat = 10
    static let cardTint = dyn(0x0E1420, 0xFFFFFF, 0.35, 0.78)
    static let track = dyn(0x8CA5DC, 0x1E2846, 0.10, 0.08)
    static let panelOff = dyn(0x141B2B, 0xD6DCE8)

    // Type
    static func number(_ size: CGFloat, _ weight: Font.Weight = .semibold) -> Font {
        .system(size: size, weight: weight, design: .rounded).monospacedDigit()
    }
    static func mono(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight, design: .monospaced)
    }
}

extension NSColor {
    convenience init(hex: UInt32, alpha: CGFloat = 1) {
        self.init(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
    }
}

/// Near-black gradient + faint 32 pt grid + amber (top-left) and violet (top-right) glows.
struct AppBackground: View {
    private var glass = GlassReader()
    var body: some View {
        if glass.active {
            // Liquid Glass: the desktop and windows behind blur through; the theme sits on top at
            // `windowOpacity`.
            ZStack {
                BehindWindowBlur()
                // Flattened into one Metal layer: gradient, grid and glows composite once instead
                // of as separate layers under every glass sample.
                themed.drawingGroup().opacity(glass.windowOpacity)
            }
            .ignoresSafeArea()
        } else {
            themed
        }
    }

    private var themed: some View {
        ZStack {
            LinearGradient(colors: [T.bgTop, T.bgBottom], startPoint: .top, endPoint: .bottom)
            Canvas { ctx, size in
                var p = Path()
                var x: CGFloat = 0
                while x < size.width { p.move(to: CGPoint(x: x, y: 0)); p.addLine(to: CGPoint(x: x, y: size.height)); x += 32 }
                var y: CGFloat = 0
                while y < size.height { p.move(to: CGPoint(x: 0, y: y)); p.addLine(to: CGPoint(x: size.width, y: y)); y += 32 }
                ctx.stroke(p, with: .color(T.stroke.opacity(0.62)), lineWidth: 0.5)
            }
            GeometryReader { g in
                RadialGradient(colors: [T.solar.opacity(0.16), .clear], center: .topLeading, startRadius: 0,
                               endRadius: max(g.size.width, 600) * 0.45)
                RadialGradient(colors: [T.importC.opacity(0.14), .clear], center: .topTrailing, startRadius: 0,
                               endRadius: max(g.size.width, 600) * 0.40)
            }
        }
        .ignoresSafeArea()
    }
}

// MARK: - Liquid Glass (macOS 26+)

/// Whether the Liquid Glass look draws: always on macOS 26+, except with the system's Reduce
/// Transparency (then the opaque pre-glass look). Read from the environment, so it follows the
/// system setting live. Older systems keep the material look.
struct GlassReader: DynamicProperty {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    /// Theme background over the behind-window blur.
    var windowOpacity: Double { 0.55 }
    /// Card tint over the glass (0 = pure glass, 1 = the shipped tint).
    var cardFill: Double { 0.35 }
    /// System Increase Contrast: stronger card borders.
    var increasedContrast: Bool { contrast == .increased }
    var active: Bool {
        guard !reduceTransparency, !ScreenshotDemo.capturing else { return false }
        if #available(macOS 26.0, *) { return true } else { return false }
    }
}

/// Light / dark tint laid over glass so card text keeps its contrast (at `GlassReader.cardFill`).
private let glassCardTint = T.dyn(0x0E1420, 0xFFFFFF, 0.55, 0.85)

struct CardModifier: ViewModifier {
    var padding: CGFloat = 16
    private var glass = GlassReader()
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    init(padding: CGFloat = 16) { self.padding = padding }

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        let laidOut = content.padding(padding).frame(maxWidth: .infinity, alignment: .topLeading)
        if glass.active, #available(macOS 26.0, *) {
            // System glass, a light tint for legibility, the hairline and the top sheen of the
            // shipped card.
            laidOut
                .background(shape.fill(glassCardTint.opacity(glass.cardFill)))
                .glassEffect(.regular, in: shape)
                .overlay {
                    // Increase Contrast: a clearly visible border instead of the hairline.
                    shape.strokeBorder(glass.increasedContrast ? T.text2 : T.stroke, lineWidth: glass.increasedContrast ? 1.5 : 1)
                    // 1 px white top highlight (15 %) catching the light.
                    shape.strokeBorder(LinearGradient(colors: [.white.opacity(0.15), .clear], startPoint: .top,
                                                      endPoint: UnitPoint(x: 0.5, y: 0.18)), lineWidth: 1)
                }
                // No extra blur shadow: the glass draws its own edge, and an offscreen-rendered
                // shadow per card was the costliest thing on screen while the window moved.
        } else {
            laidOut
                .background {
                    if reduceTransparency {
                        shape.fill(Color(nsColor: .windowBackgroundColor))
                    } else {
                        shape.fill(.ultraThinMaterial)
                    }
                    shape.fill(T.cardTint)
                }
                .overlay { strokes(shape) }
        }
    }

    @ViewBuilder private func strokes(_ shape: RoundedRectangle) -> some View {
        shape.strokeBorder(T.stroke, lineWidth: 1)
        shape.strokeBorder(LinearGradient(colors: [.white.opacity(0.10), .clear], startPoint: .top,
                                          endPoint: UnitPoint(x: 0.5, y: 0.12)), lineWidth: 1)
    }
}

/// Top banners: a solid strip (pre-glass look), or — Liquid Glass — a floating rounded glass bar tinted
/// with the banner colour. `rule` draws the shipped bottom hairline.
struct BannerBackground: ViewModifier {
    var color: Color
    var glassTint: Color
    var rule: Color?
    private var glass = GlassReader()
    init(color: Color, glassTint: Color, rule: Color? = nil) { self.color = color; self.glassTint = glassTint; self.rule = rule }

    func body(content: Content) -> some View {
        if glass.active, #available(macOS 26.0, *) {
            content
                .glassEffect(.regular.tint(glassTint), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .padding(.horizontal, 10).padding(.top, 6)
        } else {
            content
                .background(color)
                .overlay(alignment: .bottom) { if let rule { Rectangle().fill(rule).frame(height: 1) } }
        }
    }
}

/// Floating round transport buttons (play / pause): glass prominent with Liquid Glass.
struct TransportButtonStyle: ViewModifier {
    var tint: Color
    var prominent = true
    private var glass = GlassReader()
    init(tint: Color, prominent: Bool = true) { self.tint = tint; self.prominent = prominent }
    func body(content: Content) -> some View {
        if glass.active, #available(macOS 26.0, *) {
            if prominent { content.buttonStyle(.glassProminent).tint(tint).buttonBorderShape(.circle) }
            else { content.buttonStyle(.glass).buttonBorderShape(.circle) }
        } else {
            if prominent { content.buttonStyle(.borderedProminent).tint(tint).buttonBorderShape(.circle) }
            else { content.buttonStyle(.borderless) }
        }
    }
}

/// Main-window move / live-resize tracker (Liquid Glass): `moving` turns true on the first move or
/// resize step and false 0.25 s after the last, so animations can pause while the glass re-samples.
struct WindowMotionProbe: NSViewRepresentable {
    var onChange: (Bool) -> Void
    final class Probe: NSView {
        var onChange: ((Bool) -> Void)?
        private var tokens: [NSObjectProtocol] = []
        private var moving = false
        private var resizing = false
        private var settle: DispatchWorkItem?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            tokens.forEach(NotificationCenter.default.removeObserver); tokens = []
            guard let window else { return }
            let nc = NotificationCenter.default
            tokens.append(nc.addObserver(forName: NSWindow.willMoveNotification, object: window, queue: .main) { [weak self] _ in self?.bump() })
            tokens.append(nc.addObserver(forName: NSWindow.didMoveNotification, object: window, queue: .main) { [weak self] _ in self?.bump() })
            tokens.append(nc.addObserver(forName: NSWindow.willStartLiveResizeNotification, object: window, queue: .main) { [weak self] _ in
                self?.resizing = true; self?.set(true) })
            tokens.append(nc.addObserver(forName: NSWindow.didEndLiveResizeNotification, object: window, queue: .main) { [weak self] _ in
                self?.resizing = false; self?.bump() })
            tokens.append(nc.addObserver(forName: NSWindow.didResizeNotification, object: window, queue: .main) { [weak self] _ in self?.bump() })
        }
        private func bump() {
            set(true)
            settle?.cancel()
            let w = DispatchWorkItem { [weak self] in if self?.resizing == false { self?.set(false) } }
            settle = w
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: w)
        }
        private func set(_ v: Bool) { if moving != v { moving = v; onChange?(v) } }
        deinit { tokens.forEach(NotificationCenter.default.removeObserver) }
    }
    func makeNSView(context: Context) -> Probe { let p = Probe(); p.onChange = onChange; return p }
    func updateNSView(_ p: Probe, context: Context) { p.onChange = onChange }
}

/// Groups neighbouring glass shapes so they blend and morph together (Liquid Glass only).
struct GlassGroup<Content: View>: View {
    var spacing: CGFloat = 8
    @ViewBuilder var content: Content
    private var glass = GlassReader()
    init(spacing: CGFloat = 8, @ViewBuilder content: () -> Content) { self.spacing = spacing; self.content = content() }
    var body: some View {
        if glass.active, #available(macOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) { content }
        } else {
            content
        }
    }
}

extension View {
    func bannerBackground(_ color: Color, glassTint: Color? = nil, rule: Color? = nil) -> some View {
        modifier(BannerBackground(color: color, glassTint: glassTint ?? color.opacity(0.8), rule: rule))
    }
    func glassGroup(spacing: CGFloat = 0) -> some View { GlassGroup(spacing: spacing) { self } }
    func transportButton(tint: Color, prominent: Bool = true) -> some View {
        modifier(TransportButtonStyle(tint: tint, prominent: prominent))
    }
}

extension View {
    func card(padding: CGFloat = 16) -> some View { modifier(CardModifier(padding: padding)) }
    /// Liquid Glass for floating controls on macOS 26+ (scheduled by the system, follows Reduce
    /// Transparency / Increase Contrast); a material on older systems.
    func glass<S: Shape>(in shape: S, interactive: Bool = false) -> some View {
        modifier(GlassBackground(shape: shape, interactive: interactive))
    }
}

struct GlassBackground<S: Shape>: ViewModifier {
    var shape: S
    var interactive = false
    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content.glassEffect(interactive ? .regular.interactive() : .regular, in: shape)
        } else {
            content.background(.regularMaterial, in: shape)
        }
    }
}

/// Native-control buttons: Liquid Glass style on macOS 26+, bordered before.
struct NativeButtonStyle: ViewModifier {
    var prominent = false
    private var glass = GlassReader()
    init(prominent: Bool = false) { self.prominent = prominent }
    func body(content: Content) -> some View {
        if glass.active, #available(macOS 26.0, *) {
            // Liquid Glass: secondary buttons are clear glass, primary ones tinted glass.
            if prominent { content.buttonStyle(.glassProminent) } else { content.buttonStyle(.glass) }
        } else if #available(macOS 26.0, *) {
            // Plain glass picks up the window's tint (SunPulse blue) and reads as a primary
            // button; secondary actions stay the neutral bordered style.
            if prominent { content.buttonStyle(.glassProminent) } else { content.buttonStyle(.bordered) }
        } else {
            if prominent { content.buttonStyle(.borderedProminent) } else { content.buttonStyle(.bordered) }
        }
    }
}

extension View {
    func nativeButton(prominent: Bool = false) -> some View { modifier(NativeButtonStyle(prominent: prominent)) }
    /// Pop-up menus as in System Settings: the value and a small ⌃⌄, no bezel.
    func borderlessMenu() -> some View { modifier(BorderlessMenu()) }
}

struct BorderlessMenu: ViewModifier {
    func body(content: Content) -> some View { content.pickerStyle(.menu).buttonStyle(.borderless) }
}

/// A date / time choice without the stepper-field bezel, as in System Settings: the value as
/// borderless text with ⌃⌄, opening a calendar (dates) or a field (times) in a popover.
struct BorderlessDatePicker: View {
    var title: String
    @Binding var selection: Date
    var components: DatePickerComponents = .date
    @State private var open = false

    init(_ title: String, selection: Binding<Date>, displayedComponents: DatePickerComponents = .date) {
        self.title = title; self._selection = selection; self.components = displayedComponents
    }

    private var isTime: Bool { !components.contains(.date) }

    var body: some View {
        Button { open.toggle() } label: {
            HStack(spacing: 4) {
                Text(isTime ? selection.formatted(.site(date: .omitted, time: .shortened))
                            : selection.formatted(.site(date: .abbreviated, time: .omitted)))
                    .monospacedDigit()
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 9, weight: .semibold))
            }
            // Same weight and colour as the borderless pop-up menus beside it.
            .fontWeight(.semibold)
            .foregroundStyle(T.text)
            .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(title)
        .popover(isPresented: $open, arrowEdge: .bottom) {
            Group {
                if isTime {
                    DatePicker(title, selection: $selection, displayedComponents: components).datePickerStyle(.field)
                } else {
                    DatePicker(title, selection: $selection, displayedComponents: components).datePickerStyle(.graphical)
                        .onChange(of: selection) { open = false }
                }
            }
            .labelsHidden()
            .padding(12)
        }
    }
}

/// Text and secure fields as in System Settings: no bezel, no fill, no focus ring — the field is
/// just its text on the row (the caret shows where you type), prompts in the secondary colour.
/// Rows put the field to the right of its label, right-aligned and filling the space (`fieldRow`).
struct SunPulseFieldStyle: TextFieldStyle {
    func _body(configuration: TextField<Self._Label>) -> some View {
        configuration
            .textFieldStyle(.plain)
            .focusEffectDisabled()
    }
}

extension TextFieldStyle where Self == SunPulseFieldStyle {
    /// The app's text-field look (see `SunPulseFieldStyle`); used by every TextField and SecureField.
    static var sunPulse: SunPulseFieldStyle { SunPulseFieldStyle() }
}

/// 11 pt, uppercase, wide tracking, secondary colour.
struct CardTitle: View {
    var text: String
    var body: some View {
        Text(text.uppercased(with: .current))
            .font(.system(size: 11, weight: .semibold))
            .tracking(1.76)
            .foregroundStyle(T.text2)
    }
}

/// Large rounded number + small unit.
struct BigNumber: View {
    var value: String
    var unit: String?
    var size: CGFloat = 28
    var color: Color = T.text
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 3) {
            Text(value).font(T.number(size)).tracking(-0.02 * size).foregroundStyle(color)
            if let unit { Text(unit).font(.system(size: max(10, size * 0.42), weight: .medium)).foregroundStyle(T.text2) }
        }
        .lineLimit(1).minimumScaleFactor(0.6)
    }
}

/// Small capsule chip with an optional status dot. `beat` changes (e.g. each live update) make the
/// dot blink once; there is no endless animation, which would re-render the window every frame.
struct Chip: View {
    var text: String
    var dot: Color?
    var beat: Date? = nil
    var mono = false
    @State private var flash = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 6) {
            if let dot {
                Circle().fill(dot).frame(width: 7, height: 7)
                    .shadow(color: dot.opacity(0.9), radius: flash ? 4 : 2)
                    .opacity(flash ? 0.45 : 1)
            }
            Text(text).font(mono ? T.mono(11) : .system(size: 11, weight: .medium)).foregroundStyle(T.text)
        }
        .padding(.horizontal, 9).padding(.vertical, 4)
        .modifier(ChipBackground())
        .onChange(of: beat) { _, b in
            guard b != nil, !reduceMotion else { return }
            withAnimation(.easeOut(duration: 0.25)) { flash = true }
            withAnimation(.easeIn(duration: 0.5).delay(0.25)) { flash = false }
        }
    }
}

/// Rounded icon badge with 16 % accent fill and glow.
struct IconBadge: View {
    var symbol: String
    var color: Color
    var size: CGFloat = 26
    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.5, weight: .semibold))
            .foregroundStyle(color)
            .frame(width: size, height: size)
            .background(RoundedRectangle(cornerRadius: size * 0.3, style: .continuous).fill(color.opacity(0.16)))
            .shadow(color: color.opacity(0.35), radius: 6)
    }
}

/// Mini trend line with gradient area and an end dot.
struct Sparkline: View {
    var values: [Double]
    var color: Color
    var body: some View {
        Canvas { ctx, size in
            guard values.count >= 2, let lo = values.min(), let hi = values.max() else {
                var base = Path(); base.move(to: CGPoint(x: 0, y: size.height - 1)); base.addLine(to: CGPoint(x: size.width, y: size.height - 1))
                ctx.stroke(base, with: .color(color.opacity(0.25)), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                return
            }
            let span = max(hi - lo, 1e-6)
            let pts = values.enumerated().map { i, v in
                CGPoint(x: size.width * CGFloat(i) / CGFloat(values.count - 1),
                        y: (size.height - 4) * (1 - CGFloat((v - lo) / span)) + 2)
            }
            var line = Path(); line.addLines(pts)
            var area = line; area.addLine(to: CGPoint(x: pts.last!.x, y: size.height)); area.addLine(to: CGPoint(x: 0, y: size.height)); area.closeSubpath()
            ctx.fill(area, with: .linearGradient(Gradient(colors: [color.opacity(0.35), color.opacity(0)]),
                                                 startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
            ctx.stroke(line, with: .color(color), style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
            let end = pts.last!
            ctx.fill(Path(ellipseIn: CGRect(x: end.x - 3, y: end.y - 3, width: 6, height: 6)), with: .color(color))
        }
    }
}

/// Ring progress (used on the gateway page).
struct Ring: View {
    var fraction: Double
    var color: Color
    var lineWidth: CGFloat = 9
    var body: some View {
        ZStack {
            Circle().stroke(T.track, lineWidth: lineWidth)
            Circle().trim(from: 0, to: min(1, max(0, fraction)))
                .stroke(color, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .shadow(color: color.opacity(0.5), radius: 5)
        }
    }
}

/// Shared number formatting (locale-aware).
extension Double {
    var kW: String { formatted(.number.precision(.fractionLength(2))) + " kW" }
    var kWh: String { formatted(.number.precision(.fractionLength(1))) + " kWh" }
    var percent: String { formatted(.percent.precision(.fractionLength(0))) }
    func fixed(_ digits: Int) -> String { formatted(.number.precision(.fractionLength(digits))) }
    var signedFixed1: String { formatted(.number.precision(.fractionLength(1)).sign(strategy: .always(includingZero: false))) }
}

/// Static (non-dynamic) palette for Canvas drawing, resolved from the colour scheme.
struct Pal {
    let dark: Bool
    init(_ scheme: ColorScheme) { dark = scheme == .dark }
    private func c(_ d: UInt32, _ l: UInt32, _ a: Double = 1) -> Color { Color(nsColor: NSColor(hex: dark ? d : l, alpha: a)) }
    var solar: Color { c(0xF5B841, 0xD98E0B) }
    var solarBright: Color { c(0xFFE08A, 0xF2B233) }
    /// Night: the solar node turns into a pale blue-violet moon.
    var moon: Color { c(0x9FB4FF, 0x5A6FD0) }
    var importC: Color { c(0xA084FF, 0x7454EE) }
    var export: Color { c(0x35D99A, 0x0FA56A) }
    var home: Color { c(0x4EA8FF, 0x2479DC) }
    var idle: Color { c(0x5B6680, 0x9AA3B8) }
    var text: Color { c(0xE7ECF6, 0x161C2B) }
    var text2: Color { c(0x97A2BB, 0x56607A) }
    var nodeFill: Color { c(0x0B101B, 0xFFFFFF) }
    var chipFill: Color { c(0x121A2A, 0xFFFFFF, 0.92) }
    var stroke: Color { c(0x8CA5DC, 0x1E2846, dark ? 0.18 : 0.14) }
}

/// 24-hour clock strings regardless of the locale's 12/24-hour preference.
extension FormatStyle where Self == Date.FormatStyle {
    /// `.dateTime` in the site's time zone (FormatStyle otherwise uses the Mac's zone).
    static var site: Date.FormatStyle { Date.FormatStyle(timeZone: LocalDay.timeZone) }
    static func site(date: Date.FormatStyle.DateStyle?, time: Date.FormatStyle.TimeStyle?) -> Date.FormatStyle {
        Date.FormatStyle(date: date, time: time, timeZone: LocalDay.timeZone)
    }
}

enum Clock {
    private static func f(_ fmt: String) -> DateFormatter {
        let d = DateFormatter(); d.locale = Locale(identifier: "en_US_POSIX"); d.dateFormat = fmt; return d
    }
    private static let hmsF = f("HH:mm:ss"), hmF = f("HH:mm"), hhF = f("HH")
    static func hms(_ d: Date) -> String { hmsF.string(from: d) }
    static func hm(_ d: Date) -> String { hmF.string(from: d) }
    static func hh(_ d: Date) -> String { hhF.string(from: d) }
}

// MARK: - SunPulse cards with native controls

/// Forms as SunPulse pages: each Section is one SunPulse card (same fill, radius and hairline as
/// the overview cards) on the app's own background; rows are native controls, label on the left,
/// control on the right, thin separators between rows, grey footers. macOS 14 falls back to the
/// system's grouped form over the app background.
struct SunPulseForm: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 15.0, *) {
            content
                .formStyle(CardFormStyle())
                .labeledContentStyle(RowLabeledContentStyle())
                .toggleStyle(RowToggleStyle())
        } else {
            content.formStyle(.grouped).scrollContentBackground(.hidden)
        }
    }
}

extension View {
    func sunPulseForm() -> some View { modifier(SunPulseForm()) }
}

@available(macOS 15.0, *)
struct CardFormStyle: FormStyle {
    func makeBody(configuration: Configuration) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                ForEach(sections: configuration.content) { section in
                    VStack(alignment: .leading, spacing: 8) {
                        if !section.header.isEmpty {
                            section.header
                                .font(.system(size: 13, weight: .semibold)).foregroundStyle(T.text)
                                .padding(.horizontal, 4)
                        }
                        if !section.content.isEmpty {
                            Group(subviews: section.content) { rows in
                                VStack(alignment: .leading, spacing: 0) {
                                    ForEach(rows) { row in
                                        row.frame(maxWidth: .infinity, minHeight: 24, alignment: .leading)
                                            .padding(.vertical, 9)
                                        if row.id != rows.last?.id { Divider().overlay(T.stroke) }
                                    }
                                }
                            }
                            .padding(.horizontal, 16).padding(.vertical, 3)
                            .card(padding: 0)
                        }
                        if !section.footer.isEmpty {
                            section.footer
                                .font(.system(size: 11)).foregroundStyle(T.text2)
                                .padding(.horizontal, 4)
                        }
                    }
                }
            }
            .controlSize(.regular)
            .padding(20)
            // One glass sampling pass for all section cards (spacing 0: cards never merge).
            .glassGroup(spacing: 0)
        }
        .scrollContentBackground(.hidden)
    }
}

/// "Label (and grey detail lines) … control", like a System Settings row.
@available(macOS 15.0, *)
struct RowLabeledContentStyle: LabeledContentStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .center, spacing: 12) {
            RowLabel(label: configuration.label)
            Spacer(minLength: 8)
            configuration.content.foregroundStyle(T.text2).multilineTextAlignment(.trailing)
        }
    }
}

@available(macOS 15.0, *)
struct RowToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .center, spacing: 12) {
            RowLabel(label: configuration.label)
            Spacer(minLength: 8)
            Toggle(isOn: configuration.$isOn) { EmptyView() }
                .toggleStyle(.switch).labelsHidden()
        }
    }
}

/// First text 13 pt primary, any further texts 11 pt secondary (as Form rows show them).
@available(macOS 15.0, *)
struct RowLabel<L: View>: View {
    var label: L
    var body: some View {
        Group(subviews: label) { parts in
            VStack(alignment: .leading, spacing: 2) {
                ForEach(Array(parts.enumerated()), id: \.element.id) { i, p in
                    if i == 0 { p.font(.system(size: 13)).foregroundStyle(T.text) }
                    else { p.font(.system(size: 11)).foregroundStyle(T.text2) }
                }
            }
        }
    }
}

extension View {
    /// A native control as a form row: `title` on the left, the control (its own label hidden) on
    /// the right; `width` for text fields, otherwise the control's natural size.
    /// A text field to the right of its label, right-aligned, taking all the width the label leaves
    /// (a large click target), in the borderless system style.
    func fieldRow(_ title: String, detail: String? = nil) -> some View {
        LabeledContent {
            self.labelsHidden().textFieldStyle(.sunPulse).multilineTextAlignment(.trailing).frame(maxWidth: .infinity)
        } label: {
            Text(title)
            if let detail { Text(detail) }
        }
    }

    func formRow(_ title: String, detail: String? = nil, width: CGFloat? = nil) -> some View {
        LabeledContent {
            if let width { self.labelsHidden().frame(width: width) } else { self.labelsHidden().fixedSize() }
        } label: {
            Text(title)
            if let detail { Text(detail) }
        }
    }
}

extension View {
    /// A `ScrollViewReader` target that survives card forms (a form row's own `.id` becomes its
    /// subview identity there, so the id rides on a zero-size background instead).
    func scrollAnchor<ID: Hashable>(_ id: ID) -> some View { background(Color.clear.frame(width: 1, height: 1).id(id), alignment: .top) }
}


/// The chip's capsule: track fill + hairline (pre-glass look) or system glass.
private struct ChipBackground: ViewModifier {
    private var glass = GlassReader()
    func body(content: Content) -> some View {
        if glass.active, #available(macOS 26.0, *) {
            content.glassEffect(.regular, in: Capsule())
        } else {
            content.background(Capsule().fill(T.track)).overlay(Capsule().strokeBorder(T.stroke))
        }
    }
}


/// The system behind-window blur (Liquid Glass window background).
struct BehindWindowBlur: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.blendingMode = .behindWindow
        v.material = .underWindowBackground
        v.state = .followsWindowActiveState
        return v
    }
    func updateNSView(_ v: NSVisualEffectView, context: Context) {}
}

/// Makes the hosting window see-through while Liquid Glass draws (and opaque again when Reduce
/// Transparency turns it off). Only touches the window when the state changes.
struct WindowTransparency: NSViewRepresentable {
    var clear: Bool
    final class Probe: NSView {
        var clear = false { didSet { apply() } }
        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); apply() }
        func apply() {
            guard let w = window, w.isOpaque == clear else { return }
            DispatchQueue.main.async { [clear] in
                w.isOpaque = !clear
                w.backgroundColor = clear ? .clear : .windowBackgroundColor
            }
        }
    }
    func makeNSView(context: Context) -> Probe { let p = Probe(); p.clear = clear; return p }
    func updateNSView(_ p: Probe, context: Context) { if p.clear != clear { p.clear = clear } }
}

/// SwiftUI's own window container background stays out of the way of the see-through window.
struct ClearWindowContainer: ViewModifier {
    var clear: Bool
    func body(content: Content) -> some View {
        if clear, #available(macOS 15.0, *) {
            content.containerBackground(.clear, for: .window)
        } else {
            content
        }
    }
}
