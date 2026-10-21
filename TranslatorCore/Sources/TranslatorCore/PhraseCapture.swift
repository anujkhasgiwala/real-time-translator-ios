/// The mic side of a session, from mic PCM to finished phrases. It cuts the audio
/// into 100 ms chunks, drops the chunks `MicGate` holds back while the phone speaks,
/// and finds phrases with `PhraseSegmenter`. The player reports its speech buffers
/// here, so a phrase being captured ends when the phone starts speaking.
///
/// It's a value with no locking: the session calls it from one actor, for the mic
/// tap and the player's completions alike.
public struct PhraseCapture: Sendable {
    private var rechunker: PCMRechunker
    private var gate: MicGate
    private var segmenter: PhraseSegmenter

    public init(segmenter configuration: PhraseSegmenter.Configuration = .init(), tail: Duration = .milliseconds(250)) {
        // 100 ms, the chunk size the segmenter's rules were tuned on.
        rechunker = PCMRechunker(chunkSize: configuration.sampleRate / 10)
        gate = MicGate(tail: tail)
        segmenter = PhraseSegmenter(configuration: configuration)
    }

    /// The loudness threshold, adjustable from Diagnostics.
    public var silenceThreshold: Double {
        get { segmenter.configuration.silenceThreshold }
        set { segmenter.configuration.silenceThreshold = newValue }
    }

    /// True while a phrase is being captured.
    public var isCapturing: Bool { segmenter.isCapturing }

    /// True while the phone speaks: the "Speaking" status.
    public var isSpeaking: Bool { gate.isSpeaking }

    /// Feeds mic PCM (mono, at the segmenter's sample rate) captured at `time`.
    /// Returns the phrases it finished, oldest first, to submit in that order.
    public mutating func process(_ samples: some Collection<Int16>, at time: ContinuousClock.Instant) -> [[Int16]] {
        var phrases: [[Int16]] = []
        for chunk in rechunker.append(samples) where gate.admits(at: time) {
            if let phrase = segmenter.process(chunk) {
                phrases.append(phrase)
            }
        }
        return phrases
    }

    /// The player scheduled a speech buffer. When that starts the phone speaking,
    /// this returns the phrase that was being captured, to submit, or nil if there
    /// was none or it was quiet. A partial chunk is dropped too, so audio from before
    /// the phone spoke never joins audio from after it.
    public mutating func speechBufferScheduled() -> [Int16]? {
        guard gate.bufferScheduled() else { return nil }
        rechunker.reset()
        return segmenter.flush()
    }

    /// The player finished a speech buffer at `time`.
    public mutating func speechBufferFinished(at time: ContinuousClock.Instant) {
        gate.bufferFinished(at: time)
    }

    /// Drops the phrase being captured, for the Mic button.
    public mutating func discardPhrase() {
        rechunker.reset()
        segmenter.reset()
    }
}
