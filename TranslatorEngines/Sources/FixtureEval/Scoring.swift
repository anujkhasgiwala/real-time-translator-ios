import Foundation

/// How close two texts are, from 0 to 1: one minus their edit distance over the
/// longer length, after `normalized`. Used to compare what Gemma heard with what
/// the fixture says.
public func similarity(_ a: String, _ b: String) -> Double {
    let x = Array(normalized(a))
    let y = Array(normalized(b))
    guard !x.isEmpty || !y.isEmpty else { return 1 }
    var previous = Array(0...y.count)
    for (i, characterX) in x.enumerated() {
        var current = [i + 1] + Array(repeating: 0, count: y.count)
        for (j, characterY) in y.enumerated() {
            current[j + 1] = min(
                previous[j + 1] + 1,
                current[j] + 1,
                previous[j] + (characterX == characterY ? 0 : 1)
            )
        }
        previous = current
    }
    return 1 - Double(previous[y.count]) / Double(max(x.count, y.count))
}

/// Lowercased, with punctuation and symbols turned into spaces (except ":", which
/// times use) and runs of whitespace collapsed.
public func normalized(_ text: String) -> String {
    let separators = CharacterSet.punctuationCharacters.union(.symbols).subtracting(CharacterSet(charactersIn: ":"))
    let scalars = text.lowercased().unicodeScalars.map { separators.contains($0) ? " " : $0 }
    return String(String.UnicodeScalarView(scalars)).split(whereSeparator: \.isWhitespace).joined(separator: " ")
}

/// Whether the translation contains one of the fixture's accepted renderings of
/// its number, e.g. "7:45", "seven forty-five" or "quarter to eight". Whole words
/// only, after `normalized`, so "25" doesn't match "250". Nil when the fixture
/// lists none.
public func numbersRight(translation: String, accepted: [String]) -> Bool? {
    guard !accepted.isEmpty else { return nil }
    let haystack = " \(normalized(translation)) "
    return accepted.contains { haystack.contains(" \(normalized($0)) ") }
}
