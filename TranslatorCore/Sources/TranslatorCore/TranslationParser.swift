/// Gemma's answer for one phrase: what was heard, and its translation.
public struct ParsedTranslation: Equatable, Sendable {
    public let source: String
    public let target: String

    public init(source: String, target: String) {
        self.source = source
        self.target = target
    }
}

public enum TranslationParseError: Error, Equatable {
    /// The answer was empty or only whitespace.
    case emptyOutput
    /// No line has a "Label: value" shape, or the last one that does has an empty value.
    case noLabeledLine
    /// There was a translation line but nothing before it to use as the transcript.
    case emptySource
}

/// Splits Gemma's answer into transcript and translation. A 1:1 port of the
/// svc's TranslationParser: the last labeled line ("Spanish: ...") is the
/// translation, and everything before it is the transcript, with an optional
/// label stripped. Gemma sometimes labels the source line and sometimes leaves
/// it bare.
///
/// Known differences from the svc, for text the model doesn't produce: Swift's Regex
/// matches whole characters rather than code points, and the line split doesn't
/// break on U+001C–U+001E.
public enum TranslationParser {
    public static func parse(_ raw: String) throws -> ParsedTranslation {
        let lines = raw.split(whereSeparator: \.isNewline)
            .map(String.init)
            .filter { !$0.trimmed.isEmpty }
        guard !lines.isEmpty else { throw TranslationParseError.emptyOutput }

        var lastLabelIndex: Int?
        var lastLabelValue = ""
        for (index, line) in lines.enumerated() {
            if let value = labeledValue(line) {
                lastLabelIndex = index
                lastLabelValue = value
            }
        }
        guard let labelIndex = lastLabelIndex, !lastLabelValue.isEmpty else {
            throw TranslationParseError.noLabeledLine
        }

        let joinedSource = lines[..<labelIndex].map(\.trimmed).joined(separator: " ").trimmed
        let source = labeledValue(joinedSource) ?? joinedSource
        guard !source.isEmpty else { throw TranslationParseError.emptySource }
        return ParsedTranslation(source: source, target: lastLabelValue)
    }

    /// Splits Gemma's answer by its labels, in either order: the line labeled with the target
    /// language is the translation, and the one labeled with the source language the
    /// transcript. A transcript without its label is the unlabeled lines. With no line labeled
    /// with the target language, it falls back to `parse(_:)`, the svc's rule.
    public static func parse(_ raw: String, direction: Direction) throws -> ParsedTranslation {
        let lines = raw.split(whereSeparator: \.isNewline)
            .map(String.init)
            .filter { !$0.trimmed.isEmpty }
        guard !lines.isEmpty else { throw TranslationParseError.emptyOutput }

        var target: String?
        var source: String?
        var unlabeled: [String] = []
        for line in lines {
            if let parts = labeledParts(line) {
                if target == nil, isLabel(parts.label, of: direction.target) {
                    target = parts.value
                    continue
                }
                if source == nil, isLabel(parts.label, of: direction.source) {
                    source = parts.value
                    continue
                }
            }
            unlabeled.append(line.trimmed)
        }
        guard let target, !target.isEmpty else { return try parse(raw) }
        let transcript = source ?? unlabeled.joined(separator: " ").trimmed
        guard !transcript.isEmpty else { throw TranslationParseError.emptySource }
        return ParsedTranslation(source: transcript, target: target)
    }

    /// The translation in `partial`, an answer still coming in, once its line is complete: a
    /// line labeled with the target language, with text after the label, and a line break
    /// after it. Nil until then.
    public static func completedTranslation(in partial: String, direction: Direction) -> String? {
        guard let lastBreak = partial.lastIndex(where: \.isNewline) else { return nil }
        for line in partial[..<lastBreak].split(whereSeparator: \.isNewline) {
            if let parts = labeledParts(String(line)), isLabel(parts.label, of: direction.target), !parts.value.isEmpty {
                return parts.value
            }
        }
        return nil
    }

    /// The trimmed value after a "Label:" prefix, or nil if the line has no label.
    /// Same pattern as the svc: `^\s*([A-Za-z][A-Za-z\s.()]*?)\s*:\s*(.*)$`, except that
    /// the full-width colon of Japanese text ("Japanese：") counts as a colon too. The
    /// punctuation in the label class tolerates qualified labels like "English (US):".
    static func labeledValue(_ line: String) -> String? {
        labeledParts(line)?.value
    }

    /// The label and the trimmed value of a "Label: value" line.
    static func labeledParts(_ line: String) -> (label: String, value: String)? {
        // A line without a colon can't match. Checking first also avoids the pattern's
        // slow backtracking on colon-free lines with long runs of spaces.
        guard line.contains(where: { $0 == ":" || $0 == "：" }),
              let match = line.wholeMatch(of: #/\s*([A-Za-z][A-Za-z\s.()]*?)\s*[:：]\s*(.*)/#)
        else {
            return nil
        }
        return (String(match.output.1), String(match.output.2).trimmed)
    }

    /// Whether `label` names `language`: "Spanish", or a qualified "English (US)".
    private static func isLabel(_ label: String, of language: Language) -> Bool {
        label.lowercased().hasPrefix(language.rawValue.lowercased())
    }
}
