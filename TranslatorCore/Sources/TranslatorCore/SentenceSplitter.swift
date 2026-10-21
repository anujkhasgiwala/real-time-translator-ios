/// Splits a translation into sentences so speech can start after the first one.
/// Same rule as the svc's `(?<=[.!?])\s+`: break at a whitespace run that
/// follows a terminator. The Hindi danda (।) is added as a terminator. Each piece
/// is trimmed and empty pieces are dropped, as in the svc.
///
/// Known differences from the svc, for text the model doesn't produce: the scan
/// works on whole characters, so a combining mark right after the whitespace at a
/// break is dropped along with it, and U+001C–U+001F don't count as whitespace.
public enum SentenceSplitter {
    static let terminators: Set<Character> = [".", "!", "?", "।"]

    public static func split(_ text: String) -> [String] {
        var pieces: [String] = []
        var current = ""
        var previous: Character?
        var inBoundary = false

        for character in text {
            if character.isWhitespace {
                if inBoundary { continue }
                if let previous, terminators.contains(previous) {
                    pieces.append(current)
                    current = ""
                    inBoundary = true
                    continue
                }
            } else {
                inBoundary = false
            }
            current.append(character)
            previous = character
        }
        pieces.append(current)
        return pieces.map(\.trimmed).filter { !$0.isEmpty }
    }

    /// The pieces the voice speaks: `split(_:)`'s sentences, with a sentence shorter than
    /// `minimumCharacters` joined to the next one, and a short last one to the one before.
    /// Kokoro picks its voice style by input length, and a lone "¡Hola!" sounds wrong.
    public static func speechPieces(_ text: String, minimumCharacters: Int = 30) -> [String] {
        var pieces: [String] = []
        var pending = ""
        for sentence in split(text) {
            pending = pending.isEmpty ? sentence : pending + " " + sentence
            if pending.count >= minimumCharacters {
                pieces.append(pending)
                pending = ""
            }
        }
        if !pending.isEmpty {
            if let last = pieces.popLast() {
                pieces.append(last + " " + pending)
            } else {
                pieces.append(pending)
            }
        }
        return pieces
    }
}
