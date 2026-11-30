import SwiftUI

/// Transmission tower, the usual sign for the utility grid. SF Symbols has no pylon, so it is drawn:
/// a tapering lattice body with two cross arms and hanging insulators. Stroke it (round caps).
struct PylonShape: Shape {
    func path(in rect: CGRect) -> Path {
        // Square drawing area centred in `rect`.
        let s = min(rect.width, rect.height)
        let o = CGPoint(x: rect.midX - s / 2, y: rect.midY - s / 2)
        func p(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: o.x + x * s, y: o.y + y * s) }
        // Body edges: x of the left / right leg at height y (narrow top, wide base).
        let top = 0.12, base = 0.95
        func left(_ y: Double) -> Double { 0.43 - (y - top) / (base - top) * 0.19 }
        func right(_ y: Double) -> Double { 1 - left(y) }
        var path = Path()
        func line(_ a: CGPoint, _ b: CGPoint) { path.move(to: a); path.addLine(to: b) }
        // Peak and legs
        path.move(to: p(left(top), top)); path.addLine(to: p(0.5, 0.04)); path.addLine(to: p(right(top), top))
        line(p(left(top), top), p(left(base), base))
        line(p(right(top), top), p(right(base), base))
        // Cross arms with insulators
        for (y, half) in [(0.25, 0.40), (0.45, 0.31)] {
            line(p(0.5 - half, y), p(0.5 + half, y))
            line(p(0.5 - half + 0.02, y), p(0.5 - half + 0.02, y + 0.08))
            line(p(0.5 + half - 0.02, y), p(0.5 + half - 0.02, y + 0.08))
        }
        // Lattice: X bracing between the levels
        let levels = [0.25, 0.45, 0.70, base]
        for (a, b) in zip(levels, levels.dropFirst()) {
            line(p(left(a), a), p(right(b), b))
            line(p(right(a), a), p(left(b), b))
        }
        line(p(left(0.70), 0.70), p(right(0.70), 0.70))
        return path
    }

    static func style(_ size: CGFloat) -> StrokeStyle {
        StrokeStyle(lineWidth: max(1, size * 0.075), lineCap: .round, lineJoin: .round)
    }
}

/// The grid's icon wherever an SF Symbol name is passed around (`IconBadge`, flow nodes).
enum GridIcon {
    static let symbol = "sunpulse.pylon"
}

/// An SF Symbol, or the drawn pylon for `GridIcon.symbol`.
struct SymbolImage: View {
    var symbol: String
    var size: CGFloat
    var body: some View {
        if symbol == GridIcon.symbol {
            PylonShape().stroke(style: PylonShape.style(size)).frame(width: size, height: size)
        } else {
            Image(systemName: symbol).font(.system(size: size, weight: .semibold))
        }
    }
}
