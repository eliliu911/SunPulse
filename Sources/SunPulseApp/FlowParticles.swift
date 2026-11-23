import AppKit
import QuartzCore
import SwiftUI

/// Energy-flow particles as Core Animation layers: each dot follows its curve with a repeating
/// keyframe animation that the render server runs on its own, so the app spends no CPU per frame.
/// Layers are rebuilt only when `Spec` changes (new flow sizes / colours / view size); `running`
/// false pauses everything (window minimised or covered, popover closed).
struct FlowParticles: NSViewRepresentable {
    struct Lane: Equatable {
        var points: [CGPoint]
        var count: Int
        /// Seconds for one particle to travel the lane.
        var period: Double
        var brightness: Double
        var c0: NSColor, c1: NSColor
    }
    struct Pulse: Equatable { var center: CGPoint; var radius: CGFloat; var grow: CGFloat; var color: NSColor }
    struct Spec: Equatable {
        var size: CGSize
        var lanes: [Lane]
        var pulse: Pulse?
        var dot: CGFloat
        var glow: Bool
    }

    var spec: Spec
    var running: Bool

    final class LayerView: NSView {
        let root = CALayer()
        var current: Spec?
        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            root.isGeometryFlipped = true // SwiftUI coordinates: origin top-left
            layer?.addSublayer(root)
        }
        required init?(coder: NSCoder) { fatalError() }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func layout() { super.layout(); root.frame = bounds }

        func apply(_ spec: Spec, running: Bool) {
            if spec != current {
                current = spec
                rebuild(spec)
            }
            setRunning(running)
        }

        private func setRunning(_ on: Bool) {
            guard (root.speed != 0) != on else { return }
            if on {
                let paused = root.timeOffset
                root.speed = 1
                root.timeOffset = 0
                root.beginTime = 0
                root.beginTime = root.convertTime(CACurrentMediaTime(), from: nil) - paused
            } else {
                root.timeOffset = root.convertTime(CACurrentMediaTime(), from: nil)
                root.speed = 0
            }
        }

        private func rebuild(_ spec: Spec) {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            root.sublayers?.forEach { $0.removeFromSuperlayer() }
            let now = root.convertTime(CACurrentMediaTime(), from: nil)
            for lane in spec.lanes where lane.points.count > 1 {
                let path = CGMutablePath()
                path.addLines(between: lane.points)
                for i in 0..<lane.count {
                    // A head dot plus two fading trail dots, slightly behind on the same path.
                    for k in 0..<3 {
                        let size = spec.dot * 2 * (1 - CGFloat(k) * 0.18)
                        let dot = CALayer()
                        dot.bounds = CGRect(x: 0, y: 0, width: size, height: size)
                        dot.cornerRadius = size / 2
                        dot.opacity = Float(lane.brightness * (1 - Double(k) * 0.3))
                        if k == 0 && spec.glow {
                            dot.shadowColor = lane.c0.cgColor
                            dot.shadowRadius = spec.dot * 2
                            dot.shadowOpacity = 0.8
                            dot.shadowOffset = .zero
                            dot.shadowPath = CGPath(ellipseIn: dot.bounds, transform: nil)
                        }
                        let move = CAKeyframeAnimation(keyPath: "position")
                        move.path = path
                        move.calculationMode = .paced
                        let color = CAKeyframeAnimation(keyPath: "backgroundColor")
                        color.values = [lane.c0.cgColor, lane.c0.cgColor, lane.c1.cgColor, lane.c1.cgColor]
                        color.keyTimes = [0, 0.45, 0.55, 1]
                        let group = CAAnimationGroup()
                        group.animations = [move, color]
                        group.duration = lane.period
                        group.repeatCount = .infinity
                        // Spread particles evenly along the lane; trail dots lag by ~1 % of the period.
                        group.beginTime = now - lane.period * (Double(i) / Double(lane.count)) + lane.period * Double(k) * 0.012
                        group.fillMode = .both
                        group.isRemovedOnCompletion = false
                        dot.add(group, forKey: "flow")
                        root.addSublayer(dot)
                    }
                }
            }
            if let p = spec.pulse {
                let ring = CAShapeLayer()
                ring.frame = CGRect(x: p.center.x - p.radius, y: p.center.y - p.radius, width: p.radius * 2, height: p.radius * 2)
                ring.path = CGPath(ellipseIn: ring.bounds, transform: nil)
                ring.fillColor = nil
                ring.strokeColor = p.color.cgColor
                ring.lineWidth = 1.5
                let scale = CABasicAnimation(keyPath: "transform.scale")
                scale.fromValue = 1
                scale.toValue = (p.radius + p.grow) / p.radius
                let fade = CABasicAnimation(keyPath: "opacity")
                fade.fromValue = 0.45
                fade.toValue = 0
                let group = CAAnimationGroup()
                group.animations = [scale, fade]
                group.duration = 2.4
                group.repeatCount = .infinity
                group.isRemovedOnCompletion = false
                ring.opacity = 0
                ring.add(group, forKey: "pulse")
                root.addSublayer(ring)
            }
            CATransaction.commit()
        }
    }

    func makeNSView(context: Context) -> LayerView { LayerView() }
    func updateNSView(_ v: LayerView, context: Context) { v.apply(spec, running: running) }
}
