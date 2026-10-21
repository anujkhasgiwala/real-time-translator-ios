import Foundation

/// Takes earlier phrases off the front of an answer. Given the session's earlier phrases
/// as context, Gemma 4 E2B often starts its answer by repeating the latest of them:
/// "Hi, how are you? What's the weather?" for "What's the weather?". The context helps it
/// translate, but nobody wants to hear the last sentence again, so the transcript, the
/// voice and the context itself get only what's new.
///
/// A phrase counts as repeated only when it's the whole of the answer's first sentences:
/// its words, compared without case or punctuation, match the start of the line and end
/// where a sentence ends, and something follows. "Hi John, how are you?" after "Hi."
/// stays whole, and so does an answer that is nothing but an earlier phrase.
public enum ContextEcho {
    public static func strip(source: String, target: String, context: [Phrase]) -> (source: String, target: String) {
        var source = source
        var target = target
        // Each pass takes off one repeated phrase; a pass that finds none ends it.
        for _ in 0..<(2 * context.count) {
            guard let next = stripOnce(source: source, target: target, context: context) else { break }
            (source, target) = next
        }
        return (source, target)
    }

    /// Takes the latest repeated phrase off the source line, and its translation off the
    /// target line, or off the target line alone. Nil when nothing repeats.
    private static func stripOnce(source: String, target: String, context: [Phrase]) -> (source: String, target: String)? {
        // The latest phrases first: they're the ones Gemma repeats.
        for phrase in context.reversed() {
            if let newSource = remainder(of: source, after: phrase.sourceText) {
                if let newTarget = remainder(of: target, after: phrase.targetText) {
                    return (newSource, newTarget)
                }
                // Translated again in other words. When both lines have as many sentences,
                // they line up, and the target drops as many as the source did.
                let repeated = SentenceSplitter.split(source).count - SentenceSplitter.split(newSource).count
                let sentences = SentenceSplitter.split(target)
                if repeated > 0, sentences.count == SentenceSplitter.split(source).count {
                    return (newSource, sentences.dropFirst(repeated).joined(separator: " "))
                }
                return (newSource, target)
            }
            if let newTarget = remainder(of: target, after: phrase.targetText) {
                return (source, newTarget)
            }
        }
        return nil
    }

    /// What follows `phrase` at the start of `text`, when the phrase's words, compared
    /// without case or punctuation, open `text` and end one of its sentences, and
    /// something follows. Nil otherwise.
    static func remainder(of text: String, after phrase: String) -> String? {
        let phraseWords = words(in: phrase).map(\.folded)
        let textWords = words(in: text)
        guard !phraseWords.isEmpty, textWords.count > phraseWords.count,
              zip(textWords, phraseWords).allSatisfy({ $0.folded == $1 })
        else { return nil }
        // Past the phrase's last word: closing punctuation and spaces, with a sentence's
        // end among them. An opening mark like "¿" starts what follows.
        var index = textWords[phraseWords.count - 1].range.upperBound
        var endsSentence = false
        while index < text.endIndex {
            let character = text[index]
            if sentenceEnds.contains(character) {
                endsSentence = true
            } else if !character.isWhitespace && !closers.contains(character) {
                break
            }
            index = text.index(after: index)
        }
        guard endsSentence else { return nil }
        let rest = text[index...].trimmingCharacters(in: .whitespacesAndNewlines)
        return rest.isEmpty ? nil : rest
    }

    static let sentenceEnds: Set<Character> = [".", "!", "?", "।", "…", "。", "！", "？"]
    static let closers: Set<Character> = [",", ";", ":", ")", "]", "\"", "'", "»", "”", "’"]

    /// The runs of letters and digits in `text`, where each sits, and each folded for
    /// comparing: lowercased, full-width forms made plain.
    private static func words(in text: String) -> [(range: Range<String.Index>, folded: String)] {
        var words: [(range: Range<String.Index>, folded: String)] = []
        var start: String.Index?
        var index = text.startIndex
        while index < text.endIndex {
            let isWordCharacter = text[index].isLetter || text[index].isNumber
            if isWordCharacter, start == nil {
                start = index
            } else if !isWordCharacter, let wordStart = start {
                words.append((wordStart..<index, fold(text[wordStart..<index])))
                start = nil
            }
            index = text.index(after: index)
        }
        if let wordStart = start {
            words.append((wordStart..<text.endIndex, fold(text[wordStart...])))
        }
        return words
    }

    private static func fold(_ word: Substring) -> String {
        word.folding(options: [.caseInsensitive, .widthInsensitive], locale: nil)
    }
}
