import SwiftUI

/// The web app's three themes (palettes.ts), kept across launches.
enum SoundscapeTheme: String, CaseIterable, Identifiable {
    case neon, emerald, magma

    var id: Self { self }

    var name: String {
        switch self {
        case .neon: "Neon"
        case .emerald: "Emerald"
        case .magma: "Magma"
        }
    }

    var palette: SoundscapePalette {
        switch self {
        case .neon:
            SoundscapePalette(background: Color(hex: 0x03040B), primary: Color(hex: 0xEC4899),
                              secondary: Color(hex: 0x06B6D4), accent: Color(hex: 0x8B5CF6))
        case .emerald:
            SoundscapePalette(background: Color(hex: 0x010705), primary: Color(hex: 0x10B981),
                              secondary: Color(hex: 0x3B82F6), accent: Color(hex: 0x14B8A6))
        case .magma:
            SoundscapePalette(background: Color(hex: 0x070301), primary: Color(hex: 0xF97316),
                              secondary: Color(hex: 0xEF4444), accent: Color(hex: 0xEAB308))
        }
    }
}

struct SoundscapePalette {
    let background: Color
    let primary: Color
    let secondary: Color
    let accent: Color
}

/// A port of the web app's SoundscapeCanvas: glowing blobs drifting behind five
/// translucent ribbons whose swing follows the voice.
///
/// The web canvas never clears: each frame paints a 12% wash of the background over the
/// last, so a moving ribbon leaves a trail of fine strands and a slow blob builds up to
/// about half its color. A SwiftUI canvas starts every frame empty, so each ribbon is
/// drawn again at the phases of the frames before, fading as the wash would, and the
/// blobs are drawn at the brightness they build up to.
struct SoundscapeView: View {
    enum Mode: Equatable {
        /// Follows the mic.
        case listening
        /// Follows the phone's voice.
        case speaking
        /// Gemma is translating: the web's simulated pulse, gentler.
        case thinking
        /// Calm: mic off, paused or stopped.
        case idle
    }

    let mode: Mode
    let palette: SoundscapePalette
    /// The level to follow, read every frame: an RMS, where speech runs about 0.01–0.2.
    let level: () -> Double
    @State private var smoother = VolumeSmoother()

    var body: some View {
        // Gemma has the GPU while translating, so the calm frames come less often.
        TimelineView(.animation(minimumInterval: mode == .listening || mode == .speaking ? 1.0 / 60 : 1.0 / 30)) { timeline in
            Canvas { context, size in
                let time = timeline.date.timeIntervalSinceReferenceDate
                let cycle = time * Self.cycleRate
                let volume = smoother.next(target(cycle: cycle), at: time)
                Self.draw(in: &context, size: size, cycle: cycle, volume: volume, palette: palette)
            }
        }
        .drawingGroup()
        .background(palette.background)
    }

    // MARK: The web's constants

    private static let waveCount = 5
    private static let fluidity = 2.4
    private static let viscosity = 1.3
    private static let bubbleDensity = 8
    /// The web adds 0.012 × fluidity a frame; the recording it's matched to ran at 120 Hz.
    private static let cycleRate = 0.012 * fluidity * 120
    /// The web's wave shapes were tuned on a desktop window this wide; narrower canvases
    /// get the same number of crests.
    private static let referenceWidth = 1_100.0
    /// The web's sizes are for a window about this tall.
    private static let referenceHeight = 650.0
    /// Trail copies of each ribbon, and the web frames between two copies.
    private static let trailCopies = 12
    private static let framesPerCopy = 1.5

    /// The web's volume scale, about 0 to 130: its analyser's average, times viscosity.
    private func target(cycle: Double) -> Double {
        switch mode {
        case .listening, .speaking:
            return Self.webVolume(rms: level())
        case .thinking:
            let prime = sin(cycle) * 35
            let sub = sin(cycle * 2.2) * 15
            let noise = cos(cycle * 6.5) * 8
            return max(0, (prime + sub + noise + 35) * Self.viscosity) * 0.5
        case .idle:
            return 0
        }
    }

    /// An RMS on the web's scale. The web's analyser reports decibels from -100 to -30 as
    /// 0...255 and averages them; this maps -60 dB to 0 and -10 dB to 110.
    private static func webVolume(rms: Double) -> Double {
        let decibels = 20 * log10(max(rms, 1e-6))
        return min(130, max(0, (decibels + 60) * 2.2))
    }

    // MARK: Drawing

    private static func draw(in context: inout GraphicsContext, size: CGSize, cycle: Double, volume: Double, palette: SoundscapePalette) {
        let width = size.width
        let height = size.height
        guard width > 0, height > 0 else { return }
        drawBubbles(in: &context, width: width, height: height, cycle: cycle, volume: volume, palette: palette)

        let amplitudeScale = height / referenceHeight
        // The glow: the web's shadowBlur, one blurred layer under all the ribbons.
        context.drawLayer { glow in
            glow.addFilter(.blur(radius: 9 * (0.5 + volume * 0.005)))
            for layer in 0..<waveCount {
                let color = layer % 2 == 0 ? palette.primary : palette.secondary
                let path = ribbon(layer: layer, width: width, height: height, cycle: cycle, volume: volume, amplitudeScale: amplitudeScale)
                glow.stroke(
                    path,
                    with: .linearGradient(
                        Gradient(colors: [color.opacity(0), color.opacity(0.35), color.opacity(0)]),
                        startPoint: .zero, endPoint: CGPoint(x: width, y: 0)
                    ),
                    lineWidth: lineWidth(layer) * 2.5
                )
            }
        }
        // The ribbons, oldest trail copy first, so the newest is drawn on top.
        for copy in stride(from: trailCopies - 1, through: 0, by: -1) {
            let lag = Double(copy) * framesPerCopy
            let fade = pow(0.88, lag)
            let copyCycle = cycle - lag * 0.012 * fluidity
            for layer in 0..<waveCount {
                let path = ribbon(layer: layer, width: width, height: height, cycle: copyCycle, volume: volume, amplitudeScale: amplitudeScale)
                let (start, middle, end) = layer % 2 == 0
                    ? (palette.primary, palette.accent, palette.secondary)
                    : (palette.secondary, palette.primary, palette.accent)
                context.stroke(
                    path,
                    with: .linearGradient(
                        Gradient(colors: [start.opacity(0.02 * fade), middle.opacity(0.4 * fade), end.opacity(0.02 * fade)]),
                        startPoint: .zero, endPoint: CGPoint(x: width, y: 0)
                    ),
                    lineWidth: lineWidth(layer)
                )
            }
        }
    }

    private static func lineWidth(_ layer: Int) -> Double {
        max(1.5, 4.5 - Double(layer) * 0.7)
    }

    /// One ribbon across the canvas, as the web draws it, with x measured on the web's
    /// width.
    private static func ribbon(layer: Int, width: Double, height: Double, cycle: Double, volume: Double, amplitudeScale: Double) -> Path {
        let phaseShift = Double(layer) * (.pi / Double(waveCount))
        let speed = 1 + Double(layer) * 0.12
        let amplitude = (volume * 0.9 + 8) * amplitudeScale
        let xScale = referenceWidth / width
        return Path { path in
            var x = 0.0
            while x <= width + 4 {
                let webX = x * xScale
                let a1 = sin(webX * 0.0025 * fluidity + cycle * speed + phaseShift)
                let a2 = cos(webX * 0.006 * fluidity - cycle * (speed * 0.75) + phaseShift)
                let y = height / 2 + a1 * amplitude + a2 * (amplitude * 0.65) + sin(webX * 0.04 + cycle * 3) * 3
                if x == 0 {
                    path.move(to: CGPoint(x: x, y: y))
                } else {
                    path.addLine(to: CGPoint(x: x, y: y))
                }
                x += 4
            }
        }
    }

    /// The web's background blobs, at the brightness its wash lets them build up to: a
    /// still blob drawn at 11% over a 12% wash settles at about half its color.
    private static func drawBubbles(in context: inout GraphicsContext, width: Double, height: Double, cycle: Double, volume: Double, palette: SoundscapePalette) {
        let scale = max(1, min(width, height) / 400)
        for index in 0..<bubbleDensity {
            let t = cycle * 0.15 + Double(index) * 20.5
            let x = width * 0.1 + (sin(t) * 0.5 + 0.5) * (width * 0.8)
            let y = height * 0.2 + (cos(t * 1.1) * 0.5 + 0.5) * (height * 0.6)
            let radius = (30 + sin(cycle * 0.5 + Double(index)) * 12 + volume * 0.6) * scale * 1.8
            let color = index % 2 == 0 ? palette.primary : palette.secondary
            let circle = Path(ellipseIn: CGRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2))
            context.fill(
                circle,
                with: .radialGradient(
                    Gradient(stops: [
                        .init(color: color.opacity(0.5), location: 0),
                        .init(color: palette.accent.opacity(0.25), location: 0.5),
                        .init(color: palette.accent.opacity(0), location: 1),
                    ]),
                    center: CGPoint(x: x, y: y), startRadius: 0, endRadius: radius
                )
            )
        }
    }
}

/// Eases the volume as the web does, 12% of the way each 120 Hz frame, whatever the
/// frame rate. A class, so drawing can update it without invalidating the view.
@MainActor
private final class VolumeSmoother {
    private var value = 0.0
    private var lastTime: Double?

    func next(_ target: Double, at time: Double) -> Double {
        let elapsed = lastTime.map { min(max(time - $0, 0), 0.1) } ?? 0
        lastTime = time
        value += (target - value) * (1 - pow(0.88, elapsed * 120))
        return value
    }
}

/// The web's faint grid over the canvas: lines every 40 points, at 2% white.
struct SoundscapeGrid: View {
    var body: some View {
        Canvas { context, size in
            var path = Path()
            for x in stride(from: 0.0, through: size.width, by: 40) {
                path.move(to: CGPoint(x: x, y: 0))
                path.addLine(to: CGPoint(x: x, y: size.height))
            }
            for y in stride(from: 0.0, through: size.height, by: 40) {
                path.move(to: CGPoint(x: 0, y: y))
                path.addLine(to: CGPoint(x: size.width, y: y))
            }
            context.stroke(path, with: .color(.white.opacity(0.02)), lineWidth: 1)
        }
        .allowsHitTesting(false)
    }
}

extension Color {
    /// A color from a 0xRRGGBB literal, as the web's palettes write them.
    init(hex: UInt32) {
        self.init(
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255
        )
    }
}
