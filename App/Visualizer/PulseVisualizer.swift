import SwiftUI

/// A soft shape that pulses with a level: the mic while listening, the phone's voice
/// while it speaks, and a gentle drift otherwise. A stand-in until the web's soundscape
/// is ported.
struct PulseVisualizer: View {
    enum Mode {
        case listening, speaking, idle, paused
    }

    let mode: Mode
    /// The level to follow, read on every frame: an RMS, where speech runs about 0.01–0.2.
    let level: () -> Double
    @State private var smoother = LevelSmoother()

    var body: some View {
        TimelineView(.animation(minimumInterval: nil, paused: mode == .paused)) { timeline in
            Canvas { context, size in
                let time = timeline.date.timeIntervalSinceReferenceDate
                let target = mode == .listening || mode == .speaking ? Self.loudness(level()) : 0
                let value = smoother.next(target, at: time)
                draw(in: &context, size: size, time: time, value: value)
            }
        }
    }

    /// 0...1, with a square root, so quiet speech still moves the shape.
    private static func loudness(_ rms: Double) -> Double {
        min(1, (max(rms, 0) / 0.12).squareRoot())
    }

    private var tint: Color {
        switch mode {
        case .listening: .blue
        case .speaking: .teal
        case .idle: .gray
        case .paused: .gray.opacity(0.5)
        }
    }

    private func draw(in context: inout GraphicsContext, size: CGSize, time: Double, value: Double) {
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        let base = min(size.width, size.height) * 0.28
        let breathing = 0.04 * sin(time * 0.9) + 0.025 * sin(time * 0.37 + 1)
        let radius = base * (1 + breathing + 0.45 * value)
        let wobble = 0.03 + 0.12 * value
        // Two faint halos, then the core.
        for layer in [2, 1, 0] {
            let spread = 1 + Double(layer) * (0.22 + 0.35 * value)
            let shape = blob(center: center, radius: radius * spread, wobble: wobble, time: time + Double(layer) * 0.7)
            let opacity = layer == 0 ? 0.9 : 0.16 / Double(layer)
            context.fill(shape, with: .color(tint.opacity(opacity)))
        }
    }

    private func blob(center: CGPoint, radius: Double, wobble: Double, time: Double) -> Path {
        Path { path in
            let steps = 72
            for step in 0...steps {
                let angle = Double(step) / Double(steps) * 2 * .pi
                let offset = 0.6 * sin(3 * angle + time * 1.3) + 0.4 * sin(5 * angle - time * 0.8)
                let distance = radius * (1 + wobble * offset)
                let point = CGPoint(x: center.x + cos(angle) * distance, y: center.y + sin(angle) * distance)
                if step == 0 {
                    path.move(to: point)
                } else {
                    path.addLine(to: point)
                }
            }
            path.closeSubpath()
        }
    }
}

/// Eases the level: quick to rise, slower to fall. A class, so drawing can update it
/// without invalidating the view.
@MainActor
private final class LevelSmoother {
    private var value = 0.0
    private var lastTime: Double?

    func next(_ target: Double, at time: Double) -> Double {
        let elapsed = lastTime.map { min(max(time - $0, 0), 0.1) } ?? 0
        lastTime = time
        let timeConstant = target > value ? 0.06 : 0.25
        value += (target - value) * (1 - exp(-elapsed / timeConstant))
        return value
    }
}
