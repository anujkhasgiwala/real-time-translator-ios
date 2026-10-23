/// Decides whether a translation is trustworthy enough to remember as context.
/// Same rules as the svc:
/// - both sides are non-empty;
/// - the target/source length ratio is within 0.3...4.0, with kanji and kana counted
///   double (`length(of:)`), which the svc doesn't need;
/// - the target contains no refusal phrases.
/// Failing translations are still shown and spoken; they just aren't remembered.
public struct TranslationValidator: Sendable {
    public let minRatio: Double
    public let maxRatio: Double
    /// Stored lowercased.
    public let refusalPatterns: [String]

    public init(
        minRatio: Double = 0.3,
        maxRatio: Double = 4.0,
        refusalPatterns: [String] = ["i cannot", "i can't translate", "as an ai", "no puedo"]
    ) {
        precondition(minRatio <= maxRatio, "minRatio must not exceed maxRatio")
        self.minRatio = minRatio
        self.maxRatio = maxRatio
        self.refusalPatterns = refusalPatterns.map { $0.lowercased() }
    }

    public func isValid(source: String, target: String) -> Bool {
        let source = source.trimmed
        let target = target.trimmed
        guard !source.isEmpty, !target.isEmpty else { return false }
        let ratio = Double(Self.length(of: target)) / Double(max(Self.length(of: source), 1))
        guard ratio >= minRatio, ratio <= maxRatio else { return false }
        // Matched by Unicode scalar, like Python's `in`.
        let lowered = target.lowercased().unicodeScalars
        return !refusalPatterns.contains { lowered.firstRange(of: $0.unicodeScalars) != nil }
    }

    /// The length the ratio compares: Unicode scalars, like Python's len(), so the thresholds
    /// mean the same thing, except that a kanji or kana counts as two. Japanese writes in one
    /// of them what takes English two or three letters: Gemma's "合計は45ドルです。" for "The
    /// total comes to forty-five dollars." is 0.26 of it by scalars, below the 0.3 that would
    /// keep it, and 0.45 counted this way.
    static func length(of text: String) -> Int {
        text.unicodeScalars.reduce(0) { $0 + (isKanjiOrKana($1) ? 2 : 1) }
    }

    /// Hiragana, katakana (also half-width) and the common kanji blocks.
    private static func isKanjiOrKana(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x3040...0x30FF, 0x31F0...0x31FF, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xFF66...0xFF9F: true
        default: false
        }
    }
}
