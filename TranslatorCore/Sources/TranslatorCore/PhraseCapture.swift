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
        // 100 ms, the chunk size the segmenter's rules were tuned on. A block a few samples
        // short of it goes out at once rather than waiting 100 ms for the next.
        rechunker = PCMRechunker(chunkSize: configuration.sampleRate / 10, minimumChunkSize: configuration.sampleRate * 9 / 100)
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
    /// Returns the segmenter's events, oldest first, to act on in that order.
    public mutating func process(_ samples: some Collection<Int16>, at time: ContinuousClock.Instant) -> [PhraseSegmenter.Event] {
        var events: [PhraseSegmenter.Event] = []
        for chunk in rechunker.append(samples) where gate.admits(at: time) {
            events += segmenter.process(chunk)
        }
        return events
    }

    /// The player scheduled a speech buffer. When that starts the phone speaking, the
    /// phrase being captured ends: this returns it, or the commit of the phrase offered
    /// early, or nil if there was none or it was quiet. A partial chunk is dropped too, so
    /// audio from before the phone spoke never joins audio from after it.
    public mutating func speechBufferScheduled() -> PhraseSegmenter.Event? {
        guard gate.bufferScheduled() else { return nil }
        rechunker.reset()
        return segmenter.flush()
    }

    /// The player finished a speech buffer at `time`.
    public mutating func speechBufferFinished(at time: ContinuousClock.Instant) {
        gate.bufferFinished(at: time)
    }

    /// Drops the phrase being captured, for the Mic button. Returns the withdrawal of the
    /// phrase offered early, if there is one.
    public mutating func discardPhrase() -> PhraseSegmenter.Event? {
        rechunker.reset()
        return segmenter.discard()
    }
}
