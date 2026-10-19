/// Splits a translation into sentences so speech can start after the first one.
/// Same rule as the svc's `(?<=[.!?])\s+`: break at a whitespace run that
/// follows a terminator. The Hindi danda (।) is added as a terminator.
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
}
