/// Voice-activity phrase detection, ported from the web UI's handleChunk and
/// enqueuePhrase:
/// - a chunk at or above the loudness threshold is speech and starts or extends a phrase;
/// - leading silence is ignored, and trailing silence is kept so endings aren't clipped;
/// - 400 ms of silence after speech ends the phrase, and a speech chunk that brings the
///   phrase to 8 s cuts it;
/// - a finished phrase that's quiet overall is dropped, so the model never gets pure noise.
///
/// Time is counted in samples, so the hang and the cap don't drift with the chunk
/// size; they fire on the first chunk that reaches them.
/// Whether a chunk is speech is decided by its RMS, though, so only 100 ms chunks
/// (1600 samples at 16 kHz) reproduce the web UI's decisions. The audio layer should
/// feed chunks of exactly that size.
public struct PhraseSegmenter: Sendable {
    public struct Configuration: Sendable, Equatable {
        /// The sample rate of the incoming PCM, which the hang and the cap are counted in.
        /// Use the same value as the pipeline's `inputSampleRate`: both describe the same audio.
        public let sampleRate: Int
        /// Adjustable in Diagnostics, because voice processing changes the iPhone's mic levels.
        public var silenceThreshold: Double
        public let silenceHangMs: Int
        public let maxPhraseMs: Int

        public init(
            sampleRate: Int = 16_000,
            silenceThreshold: Double = 0.01,
            silenceHangMs: Int = 400,
            maxPhraseMs: Int = 8_000
        ) {
            precondition(sampleRate > 0, "sampleRate must be positive")
            precondition(silenceHangMs > 0 && maxPhraseMs > 0, "silenceHangMs and maxPhraseMs must be positive")
            self.sampleRate = sampleRate
            self.silenceThreshold = silenceThreshold
            self.silenceHangMs = silenceHangMs
            self.maxPhraseMs = maxPhraseMs
            precondition(
                silenceHangSamples > 0 && maxPhraseSamples > 0,
                "silenceHangMs and maxPhraseMs must each be at least one sample long"
            )
        }

        var silenceHangSamples: Int { silenceHangMs * sampleRate / 1000 }
        var maxPhraseSamples: Int { maxPhraseMs * sampleRate / 1000 }
    }

    public var configuration: Configuration
    private var current: [Int16] = []
    private var inSpeech = false
    private var silenceSamples = 0

    public init(configuration: Configuration = .init()) {
        self.configuration = configuration
    }

    /// True while a phrase is being captured.
    public var isCapturing: Bool { inSpeech }

    /// Feeds one chunk, normally 100 ms (see above). Returns a finished phrase, or nil.
    public mutating func process(_ chunk: [Int16]) -> [Int16]? {
        guard !chunk.isEmpty else { return nil }

        if PCM.rms(chunk) >= configuration.silenceThreshold {
            inSpeech = true
            silenceSamples = 0
            current.append(contentsOf: chunk)
            // A pauseless monologue never reaches the silence boundary, so cap it to bound latency.
            return current.count >= configuration.maxPhraseSamples ? takePhrase() : nil
        }

        guard inSpeech else { return nil }

        current.append(contentsOf: chunk)
        silenceSamples += chunk.count
        return silenceSamples >= configuration.silenceHangSamples ? takePhrase() : nil
    }

    /// Ends the phrase in progress now, for example because playback is about to start.
    /// Returns nil if nothing is in progress or if the phrase is quiet overall.
    public mutating func flush() -> [Int16]? {
        current.isEmpty ? nil : takePhrase()
    }

    /// Drops the phrase in progress.
    public mutating func reset() {
        current = []
        inSpeech = false
        silenceSamples = 0
    }

    private mutating func takePhrase() -> [Int16]? {
        let phrase = current
        reset()
        guard !phrase.isEmpty, PCM.rms(phrase) >= configuration.silenceThreshold else { return nil }
        return phrase
    }
}
