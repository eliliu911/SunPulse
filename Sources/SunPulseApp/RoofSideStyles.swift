import SwiftUI

// Shared pieces for the roof view's side column, header controls and orientation inspector, in
// the app's theme (the hologram's cyan as accent).

extension T {
    /// A small card inside a card.
    static let surface = dyn(0x8CA5DC, 0xF5F8FC, 0.06, 0.92)
    /// Hologram cyan (fills, strokes) and a readable cyan for text on light backgrounds.
    static let cyan = dyn(0x4FE3FF, 0x0A86A8)
    static let cyanText = dyn(0x8AF3FF, 0x066A86)
}

extension View {
    /// Sub-card: surface fill, 13 pt corners, hairline border, 14 pt padding.
    func subCard() -> some View {
        padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 13, style: .continuous).fill(T.surface))
            .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).strokeBorder(T.stroke, lineWidth: 0.5))
    }
}

/// Small, tracked, secondary-colour section title inside a sub-card.
struct SubCardTitle: View {
    var text: String
    var body: some View {
        Text(text.uppercased(with: .current))
            .font(.system(size: 10, weight: .semibold)).tracking(1.4)
            .foregroundStyle(T.text2)
    }
}

/// Outlined capsule tag ("推断").
struct OutlineTag: View {
    var text: String
    var color: Color = T.warn
    var body: some View {
        Text(text).font(.system(size: 9, weight: .semibold))
            .padding(.horizontal, 6).padding(.vertical, 1.5)
            .foregroundStyle(color)
            .overlay(Capsule().strokeBorder(color.opacity(0.8), lineWidth: 0.8))
    }
}

/// Custom capsule segmented control: translucent track, hairline border, selected segment in a
/// light cyan fill with cyan text. With `compact`, segments show only their icon (title as tooltip).
struct CapsuleSegments<Value: Hashable>: View {
    struct Item { var value: Value; var title: String; var icon: String }
    var items: [Item]
    @Binding var selection: Value
    var compact = false

    var body: some View {
        HStack(spacing: 2) {
            ForEach(items.indices, id: \.self) { i in
                let item = items[i], on = item.value == selection
                Button { selection = item.value } label: {
                    Group {
                        if compact { Image(systemName: item.icon).font(.system(size: 11, weight: .medium)) }
                        else { Text(item.title).font(.system(size: 11, weight: on ? .semibold : .medium)).lineLimit(1) }
                    }
                    .padding(.horizontal, compact ? 8 : 10).frame(height: 22)
                    .foregroundStyle(on ? T.cyanText : T.text2)
                    .background(Capsule().fill(on ? T.cyan.opacity(0.16) : .clear))
                    .overlay(Capsule().strokeBorder(on ? T.cyan.opacity(0.45) : .clear, lineWidth: 0.5))
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .help(item.title)
                .accessibilityLabel(item.title)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(2)
        .background(Capsule().fill(T.track))
        .overlay(Capsule().strokeBorder(T.stroke, lineWidth: 0.5))
        .fixedSize()
    }
}

/// Primary (cyan tint) and secondary (neutral) buttons for the roof view.
struct HoloButtonStyle: ButtonStyle {
    var primary = true
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 11, weight: .semibold))
            .lineLimit(1)
            .padding(.horizontal, 10).frame(height: 26)
            .foregroundStyle(primary ? T.cyanText : T.text)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(primary ? T.cyan.opacity(configuration.isPressed ? 0.26 : 0.15) : T.track.opacity(configuration.isPressed ? 2 : 1)))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(primary ? T.cyan.opacity(0.55) : T.stroke, lineWidth: 0.8))
            .opacity(enabled ? 1 : 0.4)
            .contentShape(RoundedRectangle(cornerRadius: 8))
    }
}

/// Header statistic: monospaced large number (+ unit) over a small label.
struct StatTile: View {
    var label: String
    var value: String
    var unit: String
    var color: Color
    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(value).font(T.mono(16, .semibold)).foregroundStyle(color)
                Text(unit).font(T.mono(9.5)).foregroundStyle(T.text3)
            }
            Text(label).font(.system(size: 9.5)).foregroundStyle(T.text3)
        }
        .padding(.horizontal, 10).padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(T.surface))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(T.stroke, lineWidth: 0.5))
        .fixedSize()
    }
}

/// Wraps its children onto more lines when a row runs out of width.
struct WrapLayout: Layout {
    var spacing: CGFloat = 8
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(proposal.width ?? .infinity, subviews)
        return CGSize(width: proposal.width ?? rows.map(\.w).max() ?? 0, height: rows.last.map { $0.y + $0.h } ?? 0)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for row in arrange(bounds.width, subviews) {
            var x = bounds.minX
            for i in row.items {
                let s = subviews[i].sizeThatFits(.unspecified)
                subviews[i].place(at: CGPoint(x: x, y: bounds.minY + row.y), proposal: .init(s))
                x += s.width + spacing
            }
        }
    }
    private func arrange(_ width: CGFloat, _ subviews: Subviews) -> [(items: [Int], y: CGFloat, w: CGFloat, h: CGFloat)] {
        var rows: [(items: [Int], y: CGFloat, w: CGFloat, h: CGFloat)] = []
        var cur: [Int] = [], x: CGFloat = 0, y: CGFloat = 0, h: CGFloat = 0
        for i in subviews.indices {
            let s = subviews[i].sizeThatFits(.unspecified)
            if !cur.isEmpty && x + s.width > width {
                rows.append((cur, y, x - spacing, h)); y += h + spacing; cur = []; x = 0; h = 0
            }
            cur.append(i); x += s.width + spacing; h = max(h, s.height)
        }
        if !cur.isEmpty { rows.append((cur, y, x - spacing, h)) }
        return rows
    }
}

/// "热成像" switch: grey knob when off, magenta → orange gradient when on.
struct ThermalToggle: View {
    @Binding var on: Bool
    var compact = false
    static let gradient = LinearGradient(colors: [Color(red: 0.65, green: 0.17, blue: 0.38), Color(red: 0.93, green: 0.41, blue: 0.15)],
                                         startPoint: .leading, endPoint: .trailing)
    var body: some View {
        Button { withAnimation(.easeInOut(duration: 0.18)) { on.toggle() } } label: {
            HStack(spacing: 6) {
                Image(systemName: "thermometer.medium").font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(on ? AnyShapeStyle(Self.gradient) : AnyShapeStyle(T.text2))
                if !compact {
                    Text(L("roof.thermal")).font(.system(size: 11, weight: on ? .semibold : .medium))
                        .foregroundStyle(on ? T.text : T.text2)
                }
                ZStack(alignment: on ? .trailing : .leading) {
                    Capsule().fill(on ? AnyShapeStyle(Self.gradient) : AnyShapeStyle(T.track))
                        .overlay(Capsule().strokeBorder(on ? .clear : T.stroke, lineWidth: 0.5))
                    Circle().fill(on ? Color.white : T.idle).padding(2)
                        .shadow(color: .black.opacity(0.2), radius: 1, y: 0.5)
                }
                .frame(width: 26, height: 15)
            }
            .padding(.leading, 9).padding(.trailing, 4).frame(height: 26)
            .background(Capsule().fill(T.track))
            .overlay(Capsule().strokeBorder(T.stroke, lineWidth: 0.5))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(L("roof.thermal.help"))
        .accessibilityLabel(L("roof.thermal"))
        .accessibilityValue(on ? Text(L("a11y.on")) : Text(L("a11y.off")))
        .fixedSize()
    }
}
