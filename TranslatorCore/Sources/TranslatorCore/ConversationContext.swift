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
/// per-direction deques. It lives for one session: the app creates a fresh one
/// on every Start.
public struct ConversationContext: Sendable {
    public let maxPhrases: Int
    private var storage: [Direction: [Phrase]] = [:]

    public init(maxPhrases: Int = 10) {
        self.maxPhrases = maxPhrases
    }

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
