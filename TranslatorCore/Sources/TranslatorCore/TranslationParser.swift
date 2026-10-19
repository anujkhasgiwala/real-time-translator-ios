public struct ParsedTranslation: Equatable, Sendable {
    public let source: String
    public let target: String

    public init(source: String, target: String) {
        self.source = source
        self.target = target
    }
}

public enum TranslationParseError: Error, Equatable {
    case emptyOutput
    case noLabeledLine
    case emptySource
}

/// Splits Gemma's answer into transcript and translation. A 1:1 port of the
/// svc's TranslationParser: the last labeled line ("Spanish: ...") is the
/// translation, and everything before it is the transcript, with an optional
/// label stripped. Gemma sometimes labels the source line and sometimes leaves
/// it bare.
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

    /// The trimmed value after a "Label:" prefix, or nil if the line has no label.
    /// Same pattern as the svc: `^\s*([A-Za-z][A-Za-z\s.()]*?)\s*:\s*(.*)$`. The
    /// punctuation in the label class tolerates qualified labels like "English (US):".
    static func labeledValue(_ line: String) -> String? {
        guard let match = line.wholeMatch(of: #/\s*([A-Za-z][A-Za-z\s.()]*?)\s*:\s*(.*)/#) else {
            return nil
        }
        return String(match.output.2).trimmed
    }
}
