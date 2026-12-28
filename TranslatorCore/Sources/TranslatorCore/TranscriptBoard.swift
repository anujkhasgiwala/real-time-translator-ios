/// What the Translator screen shows, folded from one pipeline's events: the
/// transcript rows, the phrases being translated, and the error states. Make one
/// per session, since phrase ids restart at 1 with each pipeline.
public struct TranscriptBoard: Equatable, Sendable {
    public enum Row: Equatable, Sendable, Identifiable {
        /// What was said and its translation.
        case translated(TranscriptEntry)
        /// The model answered, but not in the two-line format: "Couldn't make that out".
        case unintelligible(phraseID: Int)

        public var id: Int {
            switch self {
            case .translated(let entry): entry.phraseID
            case .unintelligible(let phraseID): phraseID
            }
        }
    }

    /// Oldest first.
    public private(set) var rows: [Row] = []
    /// Phrases between `.translating` and their outcome: the "Translating" status.
    public private(set) var translating: Set<Int> = []
    /// Translations whose line is complete while the model writes the transcript, by phrase
    /// id. Each goes when its phrase's outcome comes.
    public private(set) var earlyTranslations: [Int: String] = [:]
    /// True from a model error until the next phrase comes back: the "Translation
    /// failed" banner.
    public private(set) var showsFailure = false
    /// Set when the pipeline gave up after too many model errors in a row. The
    /// session stops and shows it.
    public private(set) var fatalMessage: String?
    /// True once the session stopped or `events` ended. Later events are ignored.
    public private(set) var hasEnded = false

    public init() {}

    public mutating func apply(_ event: PipelineEvent) {
        guard !hasEnded else { return }
        switch event {
        case .translating(let phraseID):
            translating.insert(phraseID)
        case .translation(let phraseID, let text):
            guard !rows.contains(where: { $0.id == phraseID }) else { return }
            earlyTranslations[phraseID] = text
        case .noSpeech(let phraseID):
            finish(phraseID, failed: false)
        case .unintelligible(let phraseID, _):
            finish(phraseID, failed: false)
            rows.append(.unintelligible(phraseID: phraseID))
        case .transcript(let entry):
            finish(entry.phraseID, failed: false)
            rows.append(.translated(entry))
        case .modelError(let phraseID, _):
            finish(phraseID, failed: true)
        case .fatal(let message):
            fatalMessage = message
            end()
        case .speech, .speechSkipped, .speechDone:
            break  // for the player
        }
    }

    /// Call when the session stops or `events` ends: nothing is in flight any more.
    public mutating func end() {
        translating.removeAll()
        earlyTranslations.removeAll()
        hasEnded = true
    }

    private mutating func finish(_ phraseID: Int, failed: Bool) {
        translating.remove(phraseID)
        earlyTranslations[phraseID] = nil
        showsFailure = failed
    }
}
