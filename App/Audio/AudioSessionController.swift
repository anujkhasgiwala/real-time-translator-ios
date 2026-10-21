#if os(iOS)
@preconcurrency import AVFoundation
#endif
import Foundation

/// The app's audio session: play-and-record, on the loudspeaker unless headphones are in,
/// with Bluetooth A2DP allowed. What would cut a session's audio short (a call, Siri,
/// headphones coming or going) arrives through `onEvent`, and the session pauses.
///
/// The Mac has no AVAudioSession, so there it does nothing; the Mac builds the app's
/// code only to check it compiles.
@MainActor
final class AudioSessionController {
    enum Event {
        /// A call, Siri or an alarm took the audio.
        case interrupted
        /// A device came or went: headphones, a car, a speaker.
        case routeChanged
        /// The system's audio daemon restarted; every audio object is gone.
        case mediaServicesReset
    }

    var onEvent: ((Event) -> Void)?
    private var observers: [any NSObjectProtocol] = []

    #if os(iOS)
    /// Sets the category and activates the session, again after an interruption too. Both
    /// block for a while, so they run on `AudioControl`'s queue.
    func activate() async throws {
        try await AudioControl.run {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetoothA2DP])
            try session.setActive(true)
        }
        observe()
    }

    /// Deactivates the session on `AudioControl`'s queue, without waiting: a session that
    /// activates later queues up behind it.
    func deactivate() {
        stopObserving()
        AudioControl.queue.async {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    /// The handlers run on the posting thread and hand the event to the main actor, so the
    /// poster never waits on the main thread.
    private func observe() {
        guard observers.isEmpty else { return }
        let center = NotificationCenter.default
        let session = AVAudioSession.sharedInstance()
        observers = [
            center.addObserver(forName: AVAudioSession.interruptionNotification, object: session, queue: nil) { [weak self] note in
                let type = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt)
                    .flatMap(AVAudioSession.InterruptionType.init(rawValue:))
                // When it ends the session stays paused, "Paused, tap to resume".
                guard type == .began else { return }
                let controller = self
                Task { @MainActor in controller?.onEvent?(.interrupted) }
            },
            center.addObserver(forName: AVAudioSession.routeChangeNotification, object: session, queue: nil) { [weak self] note in
                let reason = (note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt)
                    .flatMap(AVAudioSession.RouteChangeReason.init(rawValue:))
                // Only devices coming and going. The category and override changes are the
                // app's own, as it starts.
                guard reason == .newDeviceAvailable || reason == .oldDeviceUnavailable else { return }
                let controller = self
                Task { @MainActor in controller?.onEvent?(.routeChanged) }
            },
            center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: session, queue: nil) { [weak self] _ in
                let controller = self
                Task { @MainActor in controller?.onEvent?(.mediaServicesReset) }
            },
        ]
    }
    #else
    func activate() async throws {}

    func deactivate() {
        stopObserving()
    }
    #endif

    private func stopObserving() {
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
        }
        observers = []
    }
}
