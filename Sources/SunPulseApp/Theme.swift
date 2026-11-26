import AppKit
import SwiftUI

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
    var body: some View {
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

/// Glass card: material, 1 pt hairline, radius 16, 1 pt top highlight.
struct CardModifier: ViewModifier {
    var padding: CGFloat = 16
    func body(content: Content) -> some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .background {
                RoundedRectangle(cornerRadius: 16, style: .continuous).fill(.ultraThinMaterial)
                RoundedRectangle(cornerRadius: 16, style: .continuous).fill(T.cardTint)
            }
            .overlay {
                RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(T.stroke, lineWidth: 1)
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(LinearGradient(colors: [.white.opacity(0.10), .clear], startPoint: .top,
                                                 endPoint: UnitPoint(x: 0.5, y: 0.12)), lineWidth: 1)
            }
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
    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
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
        .background(Capsule().fill(T.track))
        .overlay(Capsule().strokeBorder(T.stroke))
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
