import AppKit
import QuartzCore
import SwiftUI

/// The moving parts of the roof view when nobody is turning it: current dot-dashes, the scan
/// ring, the PVS6 status light and the sun's halo — as Core Animation layers. The animations run
/// in the window server on its own clock (no SwiftUI redraws, no per-frame work in the app), keep
/// going whether or not the app is frontmost, and cost nothing while the window is covered.
struct FlowScene: Equatable {
    struct Segment: Equatable {
        var a: CGPoint, b: CGPoint
        var width: CGFloat
        var color: CGColor
        var edge: CGColor?          // thin dark outline (light mode)
        var phase: CGFloat          // dash offset at the segment start (screen length so far)
        var speed: Double           // px/s along the line
    }
    struct Ring: Equatable { var center: CGPoint; var points: [CGPoint]; var color: CGColor }  // points relative to centre
    struct Light: Equatable { var point: CGPoint; var color: CGColor; var blinks: Bool }
    struct Halo: Equatable { var center: CGPoint; var color: CGColor }
    var segments: [Segment] = []
    var ring: Ring?
    var light: Light?
    var halo: Halo?
    /// Hot-spot panel outlines (thermal view), pulsing red.
    var hot: [[CGPoint]] = []
    var hotColor: CGColor?

    static let dash: [NSNumber] = [3, 9]
    static let period: CGFloat = 12
}

struct RoofFlowLayer: NSViewRepresentable {
    var scene: FlowScene

    final class View: NSView {
        private var shown: FlowScene?
        /// ~24 fps is smooth for these slow motions and keeps the window server's compositing light.
        static let rate = CAFrameRateRange(minimum: 20, maximum: 30, preferred: 24)
        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil } // the canvas below handles the mouse
        override init(frame: NSRect) { super.init(frame: frame); wantsLayer = true; layer?.masksToBounds = true }
        required init?(coder: NSCoder) { fatalError() }

        func apply(_ scene: FlowScene) {
            guard scene != shown, let root = layer else { return }
            shown = scene
            CATransaction.begin(); CATransaction.setDisableActions(true)
            root.sublayers?.forEach { $0.removeFromSuperlayer() }
            let now = CACurrentMediaTime()
            if let h = scene.halo { root.addSublayer(halo(h, now)) }
            if let r = scene.ring { root.addSublayer(ring(r, now)) }
            for s in scene.segments { segment(s, now).forEach(root.addSublayer) }
            if let l = scene.light { root.addSublayer(light(l, now)) }
            if let c = scene.hotColor { for q in scene.hot { root.addSublayer(hotspot(q, c, now)) } }
            CATransaction.commit()
        }

        /// The phase depends only on the absolute media time, so a rebuild (new data, every few
        /// seconds) continues the flow instead of restarting it, and joints stay continuous.
        private func segment(_ s: FlowScene.Segment, _ now: CFTimeInterval) -> [CAShapeLayer] {
            let path = CGMutablePath(); path.move(to: s.a); path.addLine(to: s.b)
            let duration = Double(FlowScene.period) / max(1, s.speed)
            func make(_ color: CGColor, _ width: CGFloat) -> CAShapeLayer {
                let l = CAShapeLayer()
                l.path = path; l.fillColor = nil; l.strokeColor = color; l.lineWidth = width; l.lineCap = .round
                l.lineDashPattern = FlowScene.dash
                l.lineDashPhase = s.phase
                let a = CABasicAnimation(keyPath: "lineDashPhase")
                a.fromValue = s.phase; a.toValue = s.phase - FlowScene.period // dashes move toward the line's end
                a.duration = duration; a.repeatCount = .infinity
                a.timeOffset = now.truncatingRemainder(dividingBy: duration)
                a.preferredFrameRateRange = Self.rate
                l.add(a, forKey: "flow")
                return l
            }
            var out: [CAShapeLayer] = []
            if let e = s.edge { out.append(make(e, s.width + 1.4)) }
            out.append(make(s.color, s.width))
            return out
        }

        /// Expanding ring every 4 s, fading out (the projected ground ring scaled about the centre).
        /// Drawn once into a bitmap and scaled as a texture: a scaled shape layer would be
        /// re-rasterised by the window server on every frame.
        private func ring(_ r: FlowScene.Ring, _ now: CFTimeInterval) -> CALayer {
            let l = CALayer()
            let bounds = r.points.reduce(CGRect.null) { $0.union(CGRect(origin: $1, size: .zero)) }
            let half = CGSize(width: max(abs(bounds.minX), abs(bounds.maxX)) + 2, height: max(abs(bounds.minY), abs(bounds.maxY)) + 2)
            let scale = window?.backingScaleFactor ?? 2
            let w = Int(ceil(half.width * 2 * scale)), h = Int(ceil(half.height * 2 * scale))
            guard w > 0, h > 0, let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                                    space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return l }
            ctx.scaleBy(x: scale, y: scale)
            ctx.translateBy(x: half.width, y: half.height)
            ctx.scaleBy(x: 1, y: -1) // bitmap is y-up; the points are in this flipped view's y-down space
            ctx.addLines(between: r.points); ctx.closePath()
            ctx.setStrokeColor(r.color); ctx.setLineWidth(1.4); ctx.strokePath()
            l.contents = ctx.makeImage()
            l.bounds = CGRect(origin: .zero, size: CGSize(width: half.width * 2, height: half.height * 2))
            l.position = r.center
            let grow = CABasicAnimation(keyPath: "transform.scale")
            grow.fromValue = 0.0; grow.toValue = 1.0
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 1.0; fade.toValue = 0.0
            let g = CAAnimationGroup()
            g.animations = [grow, fade]; g.duration = 4; g.repeatCount = .infinity
            g.timeOffset = now.truncatingRemainder(dividingBy: 4)
            g.preferredFrameRateRange = Self.rate
            l.add(g, forKey: "scan")
            return l
        }

        /// Hot spot: a red outline whose glow and width pulse (1.2 s).
        private func hotspot(_ quad: [CGPoint], _ color: CGColor, _ now: CFTimeInterval) -> CALayer {
            let l = CAShapeLayer()
            // Just outside the panel, so it reads against the dark surround rather than the hot fill.
            let cx = quad.map(\.x).reduce(0, +) / CGFloat(max(1, quad.count)), cy = quad.map(\.y).reduce(0, +) / CGFloat(max(1, quad.count))
            let out = quad.map { q -> CGPoint in
                let dx = q.x - cx, dy = q.y - cy, d = max(1, hypot(dx, dy))
                return CGPoint(x: q.x + dx / d * 3, y: q.y + dy / d * 3)
            }
            let path = CGMutablePath(); path.addLines(between: out); path.closeSubpath()
            l.path = path; l.fillColor = nil; l.strokeColor = color; l.lineWidth = 2.2; l.lineJoin = .round
            l.shadowColor = color; l.shadowOpacity = 0.9; l.shadowRadius = 5; l.shadowOffset = .zero
            let a = CABasicAnimation(keyPath: "opacity")
            a.fromValue = 1.0; a.toValue = 0.45
            let w = CABasicAnimation(keyPath: "lineWidth")
            w.fromValue = 3.0; w.toValue = 1.6
            let g = CAAnimationGroup()
            g.animations = [a, w]; g.duration = 0.6; g.autoreverses = true; g.repeatCount = .infinity
            g.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            g.timeOffset = now.truncatingRemainder(dividingBy: 1.2)
            g.preferredFrameRateRange = Self.rate
            l.add(g, forKey: "pulse")
            return l
        }

        /// Status light: online blinks once a second; offline stays lit red.
        private func light(_ s: FlowScene.Light, _ now: CFTimeInterval) -> CALayer {
            let l = CALayer()
            l.bounds = CGRect(x: 0, y: 0, width: 5, height: 5); l.cornerRadius = 2.5
            l.position = s.point; l.backgroundColor = s.color
            l.shadowColor = s.color; l.shadowOpacity = 0.9; l.shadowRadius = 4; l.shadowOffset = .zero
            if s.blinks {
                let a = CAKeyframeAnimation(keyPath: "opacity")
                a.values = [1, 1, 0.25, 0.25]; a.keyTimes = [0, 0.55, 0.56, 1]; a.duration = 1; a.repeatCount = .infinity
                a.timeOffset = now.truncatingRemainder(dividingBy: 1)
                a.preferredFrameRateRange = Self.rate
                l.add(a, forKey: "blink")
            }
            return l
        }

        /// The sun's halo breathes slowly (3 s).
        private func halo(_ h: FlowScene.Halo, _ now: CFTimeInterval) -> CALayer {
            let l = CALayer()
            l.bounds = CGRect(x: 0, y: 0, width: 52, height: 52); l.cornerRadius = 26
            l.position = h.center; l.backgroundColor = h.color.copy(alpha: 0.10)
            let inner = CALayer()
            inner.frame = CGRect(x: 9, y: 9, width: 34, height: 34); inner.cornerRadius = 17
            inner.backgroundColor = h.color.copy(alpha: 0.18)
            l.addSublayer(inner)
            let a = CABasicAnimation(keyPath: "transform.scale")
            a.fromValue = 0.92; a.toValue = 1.08; a.duration = 1.5; a.autoreverses = true; a.repeatCount = .infinity
            a.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            a.timeOffset = now.truncatingRemainder(dividingBy: 3)
            a.preferredFrameRateRange = Self.rate
            l.add(a, forKey: "breath")
            return l
        }
    }

    func makeNSView(context: Context) -> View { View(frame: .zero) }
    func updateNSView(_ v: View, context: Context) { v.apply(scene) }
}

extension Color {
    var cg: CGColor { NSColor(self).usingColorSpace(.sRGB)?.cgColor ?? NSColor(self).cgColor }
}
