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

/// Lowercased, with runs of whitespace collapsed, and:
/// - punctuation and symbols turned into spaces, except ":", which times use;
/// - a space put between a digit and a letter, either way round, so "7:45am" reads
///   "7:45 am".
///
/// A combining mark goes with the character before it, so Devanagari vowel signs and
/// viramas stay in their word, and "बजे7" splits after the vowel sign.
///
/// tools/mac-eval/tally_numbers.py has the same rules, so it can re-tally saved runs.
public func normalized(_ text: String) -> String {
    var scalars = String.UnicodeScalarView()
    var previous = ScalarKind.other
    for scalar in text.lowercased().unicodeScalars {
        var kind = ScalarKind(scalar)
        if kind == .mark {
            kind = previous
        } else if (previous, kind) == (.digit, .letter) || (previous, kind) == (.letter, .digit) {
            scalars.append(" ")
        }
        scalars.append(kind == .separator ? " " : scalar)
        previous = kind
    }
    return String(scalars).split(whereSeparator: \.isWhitespace).joined(separator: " ")
}

/// Whether the translation contains one of the fixture's accepted renderings of its
/// number, e.g. "7:45", "seven forty-five" or "quarter to eight", as whole words after
/// `normalized`. Nil when the fixture lists none.
///
/// Whole words means "25" doesn't match "250". Digit grouping isn't understood, though:
/// punctuation inside a number becomes a space like any other, so "25,000" counts as
/// containing "25". That keeps a European price, "25,00 €", matching "25", which is the
/// likelier case in these translations.
public func numbersRight(translation: String, accepted: [String]) -> Bool? {
    guard !accepted.isEmpty else { return nil }
    let haystack = " \(normalized(translation)) "
    return accepted.contains { haystack.contains(" \(normalized($0)) ") }
}

/// How `normalized` treats a Unicode scalar, by its general category. tally_numbers.py
/// reads the same categories with unicodedata.
private enum ScalarKind {
    /// Nd: a decimal digit, in any script.
    case digit
    /// L*: a letter, in any script.
    case letter
    /// M*: a combining mark, such as a vowel sign.
    case mark
    /// P* and S*, except ":".
    case separator
    case other

    init(_ scalar: Unicode.Scalar) {
        switch scalar.properties.generalCategory {
        case .decimalNumber:
            self = .digit
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter:
            self = .letter
        case .nonspacingMark, .spacingMark, .enclosingMark:
            self = .mark
        case .connectorPunctuation, .dashPunctuation, .openPunctuation, .closePunctuation,
             .initialPunctuation, .finalPunctuation, .otherPunctuation,
             .mathSymbol, .currencySymbol, .modifierSymbol, .otherSymbol:
            self = scalar == ":" ? .other : .separator
        default:
            self = .other
        }
    }
}
