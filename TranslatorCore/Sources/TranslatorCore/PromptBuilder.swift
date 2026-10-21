/// Builds the (system, user) prompt pair for one phrase. A 1:1 port of the svc's
/// PromptBuilder, plus one optional directive (`preserveNumbers`). The output format
/// it asks for (a transcript line, then a "<Target>: <translation>" line) is what
/// TranslationParser depends on, so keep the two in sync.
public struct PromptBuilder: Sendable {
    /// Each context text is cut to this many characters, counted in Unicode
    /// scalars like Python's len().
    public let truncateChars: Int
    /// Adds a fourth directive: keep numbers, times, prices and dates exactly as
    /// spoken. Not in the svc: Gemma 4 E2B changed spoken times without it (see
    /// docs/phase0-mac-results.md). Off by default, so the prompt stays svc-exact.
    public let preserveNumbers: Bool
    /// Replaces the first directive's push for "modern social idioms" with everyday words
    /// any speaker knows. Not in the svc: on the phone, Gemma 4 E2B turned "How are you?"
    /// into the Mexican slang "¿Qué onda?". Off by default, so the prompt stays svc-exact.
    public let avoidsSlang: Bool

    public init(truncateChars: Int = 200, preserveNumbers: Bool = false, avoidsSlang: Bool = false) {
        precondition(truncateChars >= 0, "truncateChars must not be negative")
        self.truncateChars = truncateChars
        self.preserveNumbers = preserveNumbers
        self.avoidsSlang = avoidsSlang
    }

    public func build(context: [Phrase], direction: Direction) -> (system: String, user: String) {
        (systemPrompt(direction), userPrompt(context: context, direction: direction))
    }

    func systemPrompt(_ direction: Direction) -> String {
        let source = direction.source.rawValue
        let target = direction.target.rawValue
        return "You are an expert real-time polyglot interpreter. Your goal is to "
            + "provide a seamless bridge between \(source) and \(target) speakers."
            + "\n\n"
            + "Core Directives:\n"
            + (avoidsSlang ? Self.everydayDirective(direction) : Self.dialectDirective(direction))
            + "2. TONE PARITY: Match the speaker's level of familiarity. If the source is "
            + "casual, the translation must be casual.\n"
            + "3. NO METADATA: Do not include internal thoughts, apologies, or explanations "
            + "in the final output.\n"
            + (preserveNumbers ? Self.numbersDirective : "")
            + "\n"
            + "Strict Output Format (Exactly two lines):\n"
            + "\(source): <verbatim transcript of the audio>\n"
            + "\(target): <natural, idiomatic translation>"
    }

    func userPrompt(context: [Phrase], direction: Direction) -> String {
        let source = direction.source.rawValue
        let target = direction.target.rawValue
        var lines: [String] = []
        for phrase in context {
            lines.append("\(source): \(truncate(phrase.sourceText))")
            lines.append("\(target): \(truncate(phrase.targetText))")
        }
        let contextText = lines.isEmpty ? "None" : lines.joined(separator: " ")
        return "Interpret this \(source) audio into \(target) using the required two-line format. "
            + "Previous Context: \(contextText)"
    }

    func truncate(_ text: String) -> String {
        let scalars = text.unicodeScalars
        guard scalars.count > truncateChars else { return text }
        return String(String.UnicodeScalarView(scalars.prefix(truncateChars))) + "..."
    }

    static func dialectDirective(_ direction: Direction) -> String {
        "1. DIALECT ALIGNMENT: Use the most common, natural, and contemporary "
            + "spoken forms of \(direction.target.dialectHint). Prioritize modern social idioms and "
            + "conversational greetings over formal academic or textbook translations.\n"
    }

    static func everydayDirective(_ direction: Direction) -> String {
        "1. DIALECT ALIGNMENT: Use natural, everyday spoken \(direction.target.dialectHint) that any "
            + "native speaker understands. Prefer common, widely used words and greetings over "
            + "regional slang, unless the speaker uses slang.\n"
    }

    static let numbersDirective = "4. NUMBERS: Keep every number, time, price, and date exactly as spoken. "
        + "Never change a number while translating.\n"
}
