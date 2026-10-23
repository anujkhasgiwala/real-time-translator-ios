/// Splits a translation into sentences so speech can start after the first one.
/// Same rule as the svc's `(?<=[.!?])\s+`: break at a whitespace run that
/// follows a terminator. The Hindi danda (।) and Japanese 。！？ are added as
/// terminators, and the Japanese ones break with no whitespace after them too, since
/// Japanese puts none between sentences. Each piece is trimmed and empty pieces are
/// dropped, as in the svc.
///
/// Known differences from the svc, for text the model doesn't produce: the scan
/// works on whole characters, so a combining mark right after the whitespace at a
/// break is dropped along with it, and U+001C–U+001F don't count as whitespace.
public enum SentenceSplitter {
    static let terminators: Set<Character> = [".", "!", "?", "।", "。", "！", "？"]
    static let japaneseTerminators: Set<Character> = ["。", "！", "？"]

    public static func split(_ text: String) -> [String] {
        var pieces: [String] = []
        var current = ""
        var previous: Character?
        var inBoundary = false
        // The text so far ends with a Japanese terminator, perhaps with closing marks after it.
        var japaneseEnd = false

        for character in text {
            if character.isWhitespace {
                if inBoundary { continue }
                if let previous, terminators.contains(previous) || japaneseEnd {
                    pieces.append(current)
                    current = ""
                    inBoundary = true
                    continue
                }
            } else {
                // "駅はどこですか？ありがとう。" is two sentences. A closing quote or a second
                // mark ("？」", "！？") stays with the sentence it ends.
                if japaneseEnd, !inBoundary, !endsSentence(character) {
                    pieces.append(current)
                    current = ""
                }
                inBoundary = false
            }
            current.append(character)
            previous = character
            japaneseEnd = japaneseTerminators.contains(character) || japaneseEnd && endsSentence(character)
        }
        pieces.append(current)
        return pieces.map(\.trimmed).filter { !$0.isEmpty }
    }

    /// Whether `character` belongs to the end of the sentence before it: a terminator, or
    /// a closing quote or bracket.
    private static func endsSentence(_ character: Character) -> Bool {
        if terminators.contains(character) { return true }
        switch character.unicodeScalars.first?.properties.generalCategory {
        case .closePunctuation, .finalPunctuation: return true
        default: return false
        }
    }

    /// The pieces the voice speaks: `split(_:)`'s sentences, with a sentence shorter than
    /// `minimumCharacters` joined to the next one, and a short last one to the one before.
    /// Only a fragment like "Sí." or "OK." is joined: a first sentence of its own is
    /// synthesized sooner, so the voice starts sooner.
    public static func speechPieces(_ text: String, minimumCharacters: Int = 8) -> [String] {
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
