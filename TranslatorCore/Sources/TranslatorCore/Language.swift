/// The languages the translator supports. The raw value is the plain English
/// name, used end to end: in the prompts, as the output-line label the parser
/// depends on, and in the UI.
public enum Language: String, CaseIterable, Codable, Sendable, Identifiable {
    case english = "English"
    case spanish = "Spanish"
    case hindi = "Hindi"
    case french = "French"
    case italian = "Italian"
    case japanese = "Japanese"
    case malay = "Malay"

    public var id: String { rawValue }

    /// Regional register used only in the prompt's DIALECT ALIGNMENT directive.
    /// It never becomes a label, so the parser keeps seeing the plain name.
    public var dialectHint: String {
        switch self {
        case .english: "American English"
        case .spanish: "Latin American Spanish"
        // The Malay of Malaysia ("nak", "kat", "tandas"), not Indonesian, which is close to it.
        case .malay: "Malaysian Malay"
        case .hindi, .french, .italian, .japanese: rawValue
        }
    }
}

/// A translation direction: the language the speaker uses and the language
/// they're translated into. `source` and `target` are expected to differ; the
/// UI enforces this. It's `Codable` so the app can remember the last pair.
public struct Direction: Hashable, Sendable, Codable {
    public let source: Language
    public let target: Language

    public init(source: Language, target: Language) {
        self.source = source
        self.target = target
    }

    /// The other way round, for the swap button.
    public var reversed: Direction {
        Direction(source: target, target: source)
    }
}
