/// Voice-activity phrase detection, ported from the web UI's handleChunk and
/// enqueuePhrase:
/// - a chunk at or above the loudness threshold is speech and starts or extends a phrase;
/// - leading silence is ignored, and trailing silence is kept so endings aren't clipped;
/// - 400 ms of silence after speech ends the phrase, and a speech chunk that brings the
///   phrase to 8 s cuts it;
/// - a finished phrase that's quiet overall is dropped, so the model never gets pure noise.
///
/// Not in the web UI: with `provisionalHangMs`, a shorter pause offers the phrase early, so
/// the model can start on it before the pause is long enough to end it. A `.commit` follows
/// when the pause reaches `silenceHangMs`, or a `.withdraw` when the speaker goes on.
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
        /// The pause that offers the phrase early, shorter than `silenceHangMs`. Nil offers
        /// nothing early, as the web UI does.
        public let provisionalHangMs: Int?

        public init(
            sampleRate: Int = 16_000,
            silenceThreshold: Double = 0.01,
            silenceHangMs: Int = 400,
            maxPhraseMs: Int = 8_000,
            provisionalHangMs: Int? = nil
        ) {
            precondition(sampleRate > 0, "sampleRate must be positive")
            precondition(silenceHangMs > 0 && maxPhraseMs > 0, "silenceHangMs and maxPhraseMs must be positive")
            precondition(provisionalHangMs.map { $0 > 0 && $0 < silenceHangMs } ?? true,
                         "provisionalHangMs must be positive and shorter than silenceHangMs")
            self.sampleRate = sampleRate
            self.silenceThreshold = silenceThreshold
            self.silenceHangMs = silenceHangMs
            self.maxPhraseMs = maxPhraseMs
            self.provisionalHangMs = provisionalHangMs
            precondition(
                silenceHangSamples > 0 && maxPhraseSamples > 0,
                "silenceHangMs and maxPhraseMs must each be at least one sample long"
            )
        }

        var silenceHangSamples: Int { silenceHangMs * sampleRate / 1000 }
        var maxPhraseSamples: Int { maxPhraseMs * sampleRate / 1000 }
        var provisionalHangSamples: Int? { provisionalHangMs.map { $0 * sampleRate / 1000 } }
    }

    /// What a chunk, a flush or a discard produced.
    public enum Event: Equatable, Sendable {
        /// A finished phrase.
        case phrase([Int16])
        /// The phrase so far, offered early after a short pause. A `.commit` or a
        /// `.withdraw` follows.
        case provisional([Int16])
        /// The phrase offered early is finished, as it was offered.
        case commit
        /// The phrase offered early isn't finished: the speaker went on, or it was discarded.
        case withdraw
    }

    public var configuration: Configuration
    private var current: [Int16] = []
    private var inSpeech = false
    private var silenceSamples = 0
    /// A phrase was offered early and is waiting for its `.commit` or `.withdraw`.
    private var offered = false

    public init(configuration: Configuration = .init()) {
        self.configuration = configuration
    }

    /// True while a phrase is being captured.
    public var isCapturing: Bool { inSpeech }

    /// Feeds one chunk, normally 100 ms (see above). Returns what it produced, oldest first.
    public mutating func process(_ chunk: [Int16]) -> [Event] {
        guard !chunk.isEmpty else { return [] }
        var events: [Event] = []

        if PCM.rms(chunk) >= configuration.silenceThreshold {
            if offered {
                offered = false
                events.append(.withdraw)
            }
            inSpeech = true
            silenceSamples = 0
            current.append(contentsOf: chunk)
            // A pauseless monologue never reaches the silence boundary, so cap it to bound latency.
            if current.count >= configuration.maxPhraseSamples, let phrase = takePhrase() {
                events.append(.phrase(phrase))
            }
            return events
        }

        guard inSpeech else { return [] }

        current.append(contentsOf: chunk)
        silenceSamples += chunk.count
        if silenceSamples >= configuration.silenceHangSamples {
            if offered {
                reset()
                events.append(.commit)
            } else if let phrase = takePhrase() {
                events.append(.phrase(phrase))
            }
        } else if !offered, let early = configuration.provisionalHangSamples, silenceSamples >= early,
                  isLoudEnough(current) {
            offered = true
            events.append(.provisional(current))
        }
        return events
    }

    /// Ends the phrase in progress now, for example because playback is about to start: a
    /// phrase offered early is committed. Returns nil if nothing is in progress or if the
    /// phrase is quiet overall.
    public mutating func flush() -> Event? {
        if offered {
            reset()
            return .commit
        }
        return current.isEmpty ? nil : takePhrase().map(Event.phrase)
    }

    /// Drops the phrase in progress. A phrase offered early is withdrawn.
    public mutating func discard() -> Event? {
        let wasOffered = offered
        reset()
        return wasOffered ? .withdraw : nil
    }

    private mutating func reset() {
        current = []
        inSpeech = false
        silenceSamples = 0
        offered = false
    }

    private mutating func takePhrase() -> [Int16]? {
        let phrase = current
        reset()
        return isLoudEnough(phrase) ? phrase : nil
    }

    /// Whether a phrase is loud enough overall to be worth the model's time.
    private func isLoudEnough(_ phrase: [Int16]) -> Bool {
        !phrase.isEmpty && PCM.rms(phrase) >= configuration.silenceThreshold
    }
}
