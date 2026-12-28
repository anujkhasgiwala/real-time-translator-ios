/// Builds the (system, user) prompt pair for one phrase. A 1:1 port of the svc's
/// PromptBuilder, plus four options of the app's own (`preserveNumbers`,
/// `avoidsSlang`, `contextStyle` and `translationFirst`), each off by default. The
/// output format it asks for (a "<Source>: <transcript>" line and a "<Target>:
/// <translation>" line) is what TranslationParser depends on, so keep the two in sync.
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
    /// How the earlier phrases go into the user prompt.
    public let contextStyle: ContextStyle
    /// Asks for the translation line first and the transcript second. Not in the svc: the
    /// voice can start as soon as the translation line is done, while Gemma is still
    /// writing the transcript. Off by default, so the prompt stays svc-exact.
    public let translationFirst: Bool
    /// Adds a directive for audio with several people in it: a group where more than one
    /// person speaks the source language, in turn or over each other, cut into phrases that
    /// can start or end mid-sentence. Not in the svc. Off by default.
    public let groupConversation: Bool
    /// Adds a directive to keep the names of people, places, restaurants and brands as they
    /// are, never translated, spelled as in `names` when one of those is heard. Not in the
    /// svc. Off by default.
    public let keepsNames: Bool
    /// Names the user expects to come up, so Gemma spells them right: friends, the restaurant,
    /// the street. Used only with `keepsNames`; empty ones are dropped.
    public let names: [String]

    /// - `svc`: the svc's. "Previous Context:" after the task, with the phrases in the
    ///   answer's own "English: …" form, which E2B often carries on into its answer.
    /// - `separated`: the phrases as quoted pairs, marked as reference only, then a task
    ///   that names the new audio as the only thing to interpret. Not in the svc. On the
    ///   Mac, four-phrase sessions with E2B repeated an earlier phrase in 22 of 29 later
    ///   answers with `svc`, and in none of 30 with this.
    ///
    /// With no earlier phrases, both give the svc's prompt.
    public enum ContextStyle: Sendable {
        case svc, separated
    }

    public init(
        truncateChars: Int = 200,
        preserveNumbers: Bool = false,
        avoidsSlang: Bool = false,
        contextStyle: ContextStyle = .svc,
        translationFirst: Bool = false,
        groupConversation: Bool = false,
        keepsNames: Bool = false,
        names: [String] = []
    ) {
        precondition(truncateChars >= 0, "truncateChars must not be negative")
        self.truncateChars = truncateChars
        self.preserveNumbers = preserveNumbers
        self.avoidsSlang = avoidsSlang
        self.contextStyle = contextStyle
        self.translationFirst = translationFirst
        self.groupConversation = groupConversation
        self.keepsNames = keepsNames
        self.names = names.map(\.trimmed).filter { !$0.isEmpty }
    }

    /// The same prompts with another names list: the NAMES directive is on exactly when the
    /// list has a name in it.
    public func withNames(_ names: [String]) -> PromptBuilder {
        let names = names.map(\.trimmed).filter { !$0.isEmpty }
        return PromptBuilder(
            truncateChars: truncateChars,
            preserveNumbers: preserveNumbers,
            avoidsSlang: avoidsSlang,
            contextStyle: contextStyle,
            translationFirst: translationFirst,
            groupConversation: groupConversation,
            keepsNames: !names.isEmpty,
            names: names
        )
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
            + (groupConversation ? Self.groupDirective(number: preserveNumbers ? 5 : 4) : "")
            + (keepsNames ? Self.namesDirective(number: 4 + (preserveNumbers ? 1 : 0) + (groupConversation ? 1 : 0), names: names) : "")
            + "\n"
            + "Strict Output Format (Exactly two lines):\n"
            + (translationFirst
                ? "\(target): <natural, idiomatic translation>\n\(source): <verbatim transcript of the audio>"
                : "\(source): <verbatim transcript of the audio>\n\(target): <natural, idiomatic translation>")
    }

    func userPrompt(context: [Phrase], direction: Direction) -> String {
        let source = direction.source.rawValue
        let target = direction.target.rawValue
        if contextStyle == .separated, !context.isEmpty {
            let pairs = context.map { "- \"\(truncate($0.sourceText))\" → \"\(truncate($0.targetText))\"" }
            return "Previous Context (earlier in this conversation, for reference only):\n"
                + pairs.joined(separator: "\n")
                + "\n\nInterpret only this new \(source) audio into \(target) using the required two-line format. "
                + "Use the Previous Context only to understand it: never repeat or translate the Previous Context."
        }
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

    static func groupDirective(number: Int) -> String {
        "\(number). SEVERAL SPEAKERS: The audio may hold more than one person, speaking in turn or "
            + "over each other, and it may start or end in the middle of a sentence. Transcribe and "
            + "translate everything that is said, in the order it is said, on the one line each format "
            + "allows; start a new sentence where the speaker changes. Use the Previous Context to "
            + "follow who is talking about what.\n"
    }

    static func namesDirective(number: Int, names: [String]) -> String {
        var text = "\(number). NAMES: Keep the names of people, places, restaurants, shops, streets "
            + "and brands exactly as they are said, in both lines: never translate a name or swap it "
            + "for a common word that sounds like it."
        if !names.isEmpty {
            text += " These names may come up; when you hear one, spell it exactly like this: "
                + names.map { "\"\($0)\"" }.joined(separator: ", ") + "."
        }
        return text + "\n"
    }

    /// The names in a user's list, one per line or comma.
    public static func names(from list: String) -> [String] {
        list.split(whereSeparator: { $0 == "," || $0.isNewline }).map { String($0).trimmed }.filter { !$0.isEmpty }
    }

    static let numbersDirective = "4. NUMBERS: Keep every number, time, price, and date exactly as spoken. "
        + "Never change a number while translating.\n"
}
