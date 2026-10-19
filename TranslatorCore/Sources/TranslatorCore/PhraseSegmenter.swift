/// Voice-activity phrase detection, ported from the web UI's handleChunk and
/// enqueuePhrase:
/// - a chunk at or above the loudness threshold is speech and starts or extends a phrase;
/// - leading silence is ignored, and trailing silence is kept so endings aren't clipped;
/// - 400 ms of silence after speech ends the phrase, and 8 s of audio cuts it;
/// - a finished phrase that's quiet overall is dropped, so the model never gets pure noise.
public struct PhraseSegmenter: Sendable {
    public struct Configuration: Sendable, Equatable {
        public var sampleRate: Int
        public var silenceThreshold: Double
        public var silenceHangMs: Int
        public var maxPhraseMs: Int

        public init(
            sampleRate: Int = 16_000,
            silenceThreshold: Double = 0.01,
            silenceHangMs: Int = 400,
            maxPhraseMs: Int = 8_000
        ) {
            self.sampleRate = sampleRate
            self.silenceThreshold = silenceThreshold
            self.silenceHangMs = silenceHangMs
            self.maxPhraseMs = maxPhraseMs
        }
    }

    public var configuration: Configuration
    private var current: [Int16] = []
    private var inSpeech = false
    private var silenceMs = 0
    private var phraseMs = 0

    public init(configuration: Configuration = .init()) {
        self.configuration = configuration
    }

    /// True while a phrase is being captured.
    public var isCapturing: Bool { inSpeech }

    /// Feeds one chunk (normally 100 ms). Returns a finished phrase, or nil.
    public mutating func process(_ chunk: [Int16]) -> [Int16]? {
        guard !chunk.isEmpty else { return nil }
        let chunkMs = chunk.count * 1000 / configuration.sampleRate

        if PCM.rms(chunk) >= configuration.silenceThreshold {
            inSpeech = true
            silenceMs = 0
            current.append(contentsOf: chunk)
            phraseMs += chunkMs
            // A pauseless monologue never reaches the silence boundary, so cap it to bound latency.
            return phraseMs >= configuration.maxPhraseMs ? takePhrase() : nil
        }

        guard inSpeech else { return nil }

        current.append(contentsOf: chunk)
        phraseMs += chunkMs
        silenceMs += chunkMs
        return silenceMs >= configuration.silenceHangMs ? takePhrase() : nil
    }

    /// Ends the phrase in progress now, for example because playback is about to start.
    public mutating func flush() -> [Int16]? {
        current.isEmpty ? nil : takePhrase()
    }

    /// Drops the phrase in progress.
    public mutating func reset() {
        current = []
        inSpeech = false
        silenceMs = 0
        phraseMs = 0
    }

    private mutating func takePhrase() -> [Int16]? {
        let phrase = current
        reset()
        guard !phrase.isEmpty, PCM.rms(phrase) >= configuration.silenceThreshold else { return nil }
        return phrase
    }
}
