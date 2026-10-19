/// Decides whether a translation is trustworthy enough to remember as context.
/// Same rules as the svc:
/// - both sides are non-empty;
/// - the target/source length ratio is within 0.3...4.0;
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
        // Unicode scalars, like Python's len(), so the thresholds mean the same thing.
        let ratio = Double(target.unicodeScalars.count) / Double(max(source.unicodeScalars.count, 1))
        guard ratio >= minRatio, ratio <= maxRatio else { return false }
        // Matched by Unicode scalar, like Python's `in`.
        let lowered = target.lowercased().unicodeScalars
        return !refusalPatterns.contains { lowered.firstRange(of: $0.unicodeScalars) != nil }
    }
}
