import AppKit
import SwiftUI

/// Dual angled holographic confetti cannons celebrating a completed BD-R burn.
///
/// Launches ~132 metallic/diffractive particles from bottom-left (0.06, 0.96)
/// and bottom-right (0.94, 0.96) with analytical air drag, gravity, sinusoidal
/// flutter, 3D tumble foreshortening, and specular glint. Automatically stops
/// its `TimelineView` once settled (~3.8 s) so idle CPU returns to 0%.
struct ConfettiCannonView: View {
    /// Increment to fire a fresh confetti burst.
    let trigger: Int

    @State private var particles: [Particle] = []
    @State private var burstStart: Date?
    @State private var active = false

    private static let totalDuration: TimeInterval = 3.8
    private static let particleCount = 132

    private static let palette: [Color] = [
        Color(hex: 0x38BDF8), // cyan
        Color(hex: 0xF472B6), // magenta
        Color(hex: 0x34D399), // emerald
        Color(hex: 0xFBBF24), // gold
        Color(hex: 0xA78BFA), // violet
        Color(hex: 0xF8FAFC), // pearl white
    ]

    private enum ShapeKind: Int {
        case ribbon = 0
        case diamond = 1
        case disc = 2
    }

    private struct Particle {
        var originX: Double
        var originY: Double
        var vxNorm: Double
        var vyNorm: Double
        var drag: Double
        var gravityNorm: Double
        var delay: Double
        var width: Double
        var height: Double
        var spin0: Double
        var spinSpeed: Double
        var tumble0: Double
        var tumbleSpeed: Double
        var flutterAmp: Double
        var flutterFreq: Double
        var flutterPhase: Double
        var shimmerPhase: Double
        var colorIndex: Int
        var backColorIndex: Int
        var shape: ShapeKind
    }

    private struct SplitMix64 {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
        mutating func unit() -> Double {
            Double(next() >> 11) * (1.0 / Double(1 << 53))
        }
        mutating func range(_ lo: Double, _ hi: Double) -> Double {
            lo + (hi - lo) * unit()
        }
    }

    var body: some View {
        Group {
            if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                if trigger > 0 {
                    reduceMotionSparkleAccent
                }
            } else if active, let burstStart {
                TimelineView(.animation(minimumInterval: nil, paused: !active)) { timeline in
                    let elapsed = timeline.date.timeIntervalSince(burstStart)
                    Canvas { ctx, size in
                        drawBurst(in: &ctx, size: size, elapsed: elapsed)
                    }
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task(id: trigger) {
            guard trigger > 0 else { return }
            guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
                active = false
                return
            }
            particles = Self.makeParticles(seed: UInt64(trigger) &* 0x517C_C1B7_2722_0A95 ^ 0xC051_0D15_C202_6001)
            burstStart = Date()
            active = true
            try? await Task.sleep(for: .milliseconds(Int(Self.totalDuration * 1000) + 120))
            if !Task.isCancelled {
                active = false
            }
        }
    }

    /// Calm static holographic sparkle accent when macOS Reduce Motion is enabled.
    private var reduceMotionSparkleAccent: some View {
        Canvas { ctx, size in
            let spots: [(Double, Double, Double, Int)] = [
                (0.08, 0.14, 7.5, 0),
                (0.14, 0.08, 4.5, 4),
                (0.20, 0.17, 3.5, 5),
                (0.92, 0.14, 7.5, 1),
                (0.86, 0.08, 4.5, 2),
                (0.80, 0.17, 3.5, 3),
                (0.50, 0.06, 5.0, 0),
                (0.32, 0.11, 3.0, 3),
                (0.68, 0.11, 3.0, 1),
            ]
            for (nx, ny, radius, ci) in spots {
                let cx = nx * size.width
                let cy = ny * size.height
                var star = Path()
                for k in 0..<8 {
                    let angle = Double(k) * .pi / 4.0
                    let r = k.isMultiple(of: 2) ? radius : radius * 0.28
                    let pt = CGPoint(x: cx + cos(angle) * r, y: cy + sin(angle) * r)
                    if k == 0 { star.move(to: pt) } else { star.addLine(to: pt) }
                }
                star.closeSubpath()
                ctx.fill(star, with: .color(Self.palette[ci].opacity(0.65)))
            }
        }
    }

    private func drawBurst(in ctx: inout GraphicsContext, size: CGSize, elapsed: TimeInterval) {
        guard elapsed >= 0, elapsed <= Self.totalDuration, size.width > 1, size.height > 1 else { return }
        let scale = max(size.width, size.height)
        let fadeStart = Self.totalDuration - 0.85

        for p in particles {
            let t = elapsed - p.delay
            guard t > 0 else { continue }

            let expDrag = exp(-p.drag * t)
            let oneMinusExp = 1.0 - expDrag
            let vx = p.vxNorm * scale
            let vy = p.vyNorm * scale
            let g = p.gravityNorm * scale

            let flutterRamp = min(1.0, t * 2.4)
            let flutter = p.flutterAmp * sin(p.flutterFreq * t + p.flutterPhase) * flutterRamp

            let x = p.originX * size.width + (vx / p.drag) * oneMinusExp + flutter
            let y = p.originY * size.height + ((vy - g / p.drag) / p.drag) * oneMinusExp + (g / p.drag) * t

            if y > size.height + 24 || x < -24 || x > size.width + 24 { continue }

            let fade: Double = elapsed > fadeStart
                ? max(0.0, 1.0 - (elapsed - fadeStart) / (Self.totalDuration - fadeStart))
                : 1.0
            let appear = min(1.0, t / 0.04)
            let alpha = fade * appear
            guard alpha > 0.01 else { continue }

            let tumble = p.tumble0 + p.tumbleSpeed * t
            let cosTumble = cos(tumble)
            let foreshorten = max(0.14, abs(cosTumble))
            let spin = p.spin0 + p.spinSpeed * t

            let baseColor = Self.palette[cosTumble >= 0 ? p.colorIndex : p.backColorIndex]
            let glint = pow(max(0.0, cos(tumble * 2.0 + p.shimmerPhase)), 7.0)

            var piece = ctx
            piece.opacity = alpha
            piece.translateBy(x: x, y: y)
            piece.rotate(by: .radians(spin))
            piece.scaleBy(x: 1.0, y: foreshorten)

            let rect = CGRect(x: -p.width * 0.5, y: -p.height * 0.5, width: p.width, height: p.height)
            let path: Path
            switch p.shape {
            case .ribbon:
                path = Path(roundedRect: rect, cornerRadius: 1.2)
            case .diamond:
                var d = Path()
                d.move(to: CGPoint(x: 0, y: -p.height * 0.6))
                d.addLine(to: CGPoint(x: p.width * 0.55, y: 0))
                d.addLine(to: CGPoint(x: 0, y: p.height * 0.6))
                d.addLine(to: CGPoint(x: -p.width * 0.55, y: 0))
                d.closeSubpath()
                path = d
            case .disc:
                path = Path(ellipseIn: CGRect(x: -p.width * 0.42, y: -p.width * 0.42,
                                              width: p.width * 0.84, height: p.width * 0.84))
            }

            piece.fill(path, with: .color(baseColor))
            if glint > 0.12 {
                piece.fill(path, with: .color(Color.white.opacity(glint * 0.88)))
            }
        }
    }

    private static func makeParticles(seed: UInt64) -> [Particle] {
        var rng = SplitMix64(state: seed == 0 ? 1 : seed)
        var list: [Particle] = []
        list.reserveCapacity(particleCount)

        let half = particleCount / 2
        for i in 0..<particleCount {
            let fromLeft = i < half
            let originX = fromLeft ? 0.06 : 0.94
            let originY = 0.96
            // Aim inward and upward: left cannon around -60° (-π/3), right around -120° (-2π/3).
            let centerDeg = fromLeft ? -58.0 : -122.0
            let angleRad = (centerDeg + rng.range(-20.0, 20.0)) * .pi / 180.0
            let launchSpeed = rng.range(1.25, 2.25)
            let colorIdx = Int(rng.next() % UInt64(palette.count))
            let backIdx = (colorIdx + 1 + Int(rng.next() % 2)) % palette.count

            let shapeRoll = rng.unit()
            let shape: ShapeKind = shapeRoll < 0.65 ? .ribbon : (shapeRoll < 0.85 ? .diamond : .disc)
            let w = shape == .ribbon ? rng.range(6.5, 11.5) : rng.range(5.5, 8.5)
            let h = shape == .ribbon ? rng.range(3.2, 5.4) : w

            list.append(Particle(
                originX: originX,
                originY: originY,
                vxNorm: cos(angleRad) * launchSpeed,
                vyNorm: sin(angleRad) * launchSpeed,
                drag: rng.range(1.45, 2.35),
                gravityNorm: rng.range(0.75, 1.05),
                delay: rng.range(0.0, 0.24),
                width: w,
                height: h,
                spin0: rng.range(0, 2 * .pi),
                spinSpeed: rng.range(-7.5, 7.5),
                tumble0: rng.range(0, 2 * .pi),
                tumbleSpeed: rng.range(5.5, 13.5) * (rng.next().isMultiple(of: 2) ? 1 : -1),
                flutterAmp: rng.range(5.0, 14.0),
                flutterFreq: rng.range(3.2, 6.2),
                flutterPhase: rng.range(0, 2 * .pi),
                shimmerPhase: rng.range(0, 2 * .pi),
                colorIndex: colorIdx,
                backColorIndex: backIdx,
                shape: shape
            ))
        }
        return list
    }
}
