/// One remembered exchange, fed back to the model as context for later phrases.
public struct Phrase: Equatable, Sendable {
    public let sourceText: String
    public let targetText: String

    public init(sourceText: String, targetText: String) {
        self.sourceText = sourceText
        self.targetText = targetText
    }
}

/// Rolling conversation memory, kept separately per direction so that
/// English→Spanish and Spanish→English never mix. This matches the svc's
/// per-direction deques. It lives for one session (one translation run).
public struct ConversationContext: Sendable {
    public static let defaultMaxPhrases = 10

    public let maxPhrases: Int
    private var storage: [Direction: [Phrase]] = [:]

    public init(maxPhrases: Int = ConversationContext.defaultMaxPhrases) {
        precondition(maxPhrases >= 0, "maxPhrases must not be negative")
        self.maxPhrases = maxPhrases
    }

    /// The remembered phrases for a direction, oldest first.
    public func phrases(for direction: Direction) -> [Phrase] {
        storage[direction] ?? []
    }

    /// Appends a phrase, evicting the oldest beyond `maxPhrases`.
    public mutating func append(_ phrase: Phrase, for direction: Direction) {
        var phrases = storage[direction] ?? []
        phrases.append(phrase)
        if phrases.count > maxPhrases {
            phrases.removeFirst(phrases.count - maxPhrases)
        }
        storage[direction] = phrases
    }

    public mutating func removeAll() {
        storage.removeAll()
    }
}
