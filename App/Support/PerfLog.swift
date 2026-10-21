import Foundation
#if os(iOS)
import QuartzCore
#endif

/// One "[perf]" line on stdout per event, for `devicectl device process launch --console`
/// and Xcode's console: engine loads and frees with the memory they leave, each phrase's
/// timings, the thermal state, and main-thread stalls.
enum PerfLog {
    static func note(_ message: String) {
        print("[perf] \(Date.now.formatted(date: .omitted, time: .standard)) \(message)")
    }

    /// `message`, then the app's memory.
    static func noteMemory(_ message: String) {
        note("\(message) | \(MemoryReport.current().description)")
    }
}

#if os(iOS)
/// Notes each time the main thread misses its frames for 250 ms or more, which is what a
/// frozen screen looks like from inside the app. A freeze with no note means the main
/// thread kept up and something else, like the GPU, held the screen back.
@MainActor
final class StallWatch: NSObject {
    /// What was going on, for the note.
    var context: () -> String = { "" }
    private var link: CADisplayLink?
    private var lastFrame: CFTimeInterval?

    func start() {
        guard link == nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(frame(_:)))
        // A slow tick is enough to see a stall, and doesn't hold the display at 120 Hz.
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 10, maximum: 30, preferred: 30)
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    /// Stops watching, as in the background, where frames stop anyway.
    func stop() {
        link?.invalidate()
        link = nil
        lastFrame = nil
    }

    @objc private func frame(_ link: CADisplayLink) {
        defer { lastFrame = link.timestamp }
        guard let lastFrame else { return }
        let gap = link.timestamp - lastFrame
        if gap >= 0.25 {
            PerfLog.note("main thread stalled \(Int(gap * 1000)) ms \(context())")
        }
    }
}
#endif
