import Testing
@testable import TranslatorCore

@Suite struct PromptBuilderTests {
    let enEs = Direction(source: .english, target: .spanish)
    let esEn = Direction(source: .spanish, target: .english)

    // Golden values printed from real-time-translator-svc/translator_svc/prompts.py.
    static let systemEnEs = "You are an expert real-time polyglot interpreter. Your goal is to provide a seamless bridge between English and Spanish speakers.\n\nCore Directives:\n1. DIALECT ALIGNMENT: Use the most common, natural, and contemporary spoken forms of Latin American Spanish. Prioritize modern social idioms and conversational greetings over formal academic or textbook translations.\n2. TONE PARITY: Match the speaker's level of familiarity. If the source is casual, the translation must be casual.\n3. NO METADATA: Do not include internal thoughts, apologies, or explanations in the final output.\n\nStrict Output Format (Exactly two lines):\nEnglish: <verbatim transcript of the audio>\nSpanish: <natural, idiomatic translation>"
    static let systemEsEn = "You are an expert real-time polyglot interpreter. Your goal is to provide a seamless bridge between Spanish and English speakers.\n\nCore Directives:\n1. DIALECT ALIGNMENT: Use the most common, natural, and contemporary spoken forms of American English. Prioritize modern social idioms and conversational greetings over formal academic or textbook translations.\n2. TONE PARITY: Match the speaker's level of familiarity. If the source is casual, the translation must be casual.\n3. NO METADATA: Do not include internal thoughts, apologies, or explanations in the final output.\n\nStrict Output Format (Exactly two lines):\nSpanish: <verbatim transcript of the audio>\nEnglish: <natural, idiomatic translation>"
    static let userEnEsNoContext = "Interpret this English audio into Spanish using the required two-line format. Previous Context: None"

    // The svc system prompt plus the app's NUMBERS directive (docs/phase0-mac-results.md).
    static let systemEnItNumbers = "You are an expert real-time polyglot interpreter. Your goal is to provide a seamless bridge between English and Italian speakers.\n\nCore Directives:\n1. DIALECT ALIGNMENT: Use the most common, natural, and contemporary spoken forms of Italian. Prioritize modern social idioms and conversational greetings over formal academic or textbook translations.\n2. TONE PARITY: Match the speaker's level of familiarity. If the source is casual, the translation must be casual.\n3. NO METADATA: Do not include internal thoughts, apologies, or explanations in the final output.\n4. NUMBERS: Keep every number, time, price, and date exactly as spoken. Never change a number while translating.\n\nStrict Output Format (Exactly two lines):\nEnglish: <verbatim transcript of the audio>\nItalian: <natural, idiomatic translation>"

    @Test func systemPromptMatchesTheService() {
        #expect(PromptBuilder().build(context: [], direction: enEs).system == Self.systemEnEs)
        #expect(PromptBuilder().build(context: [], direction: esEn).system == Self.systemEsEn)
    }

    @Test func userPromptWithoutContextSaysNone() {
        #expect(PromptBuilder().build(context: [], direction: enEs).user == Self.userEnEsNoContext)
    }

    @Test func userPromptIncludesContextAndTruncatesLongText() {
        let context = [
            Phrase(sourceText: "Hola", targetText: "Hello"),
            Phrase(sourceText: String(repeating: "a", count: 205), targetText: "Fine"),
        ]
        let user = PromptBuilder().build(context: context, direction: esEn).user
        let expected = "Interpret this Spanish audio into English using the required two-line format. Previous Context: Spanish: Hola English: Hello Spanish: "
            + String(repeating: "a", count: 200) + "... English: Fine"
        #expect(user == expected)
    }

    @Test func dialectHintSteersRegisterWithoutChangingTheLabel() {
        let system = PromptBuilder().build(context: [], direction: enEs).system
        #expect(system.contains("Latin American Spanish"))
        #expect(system.contains("Spanish: <"))
        #expect(!system.contains("Latin American Spanish: <"))
    }

    @Test func languagesWithoutAHintUseTheirPlainName() {
        let system = PromptBuilder().build(context: [], direction: Direction(source: .english, target: .hindi)).system
        #expect(system.contains("spoken forms of Hindi."))
    }

    @Test func truncationCountsUnicodeScalarsLikePython() {
        let builder = PromptBuilder(truncateChars: 3)
        #expect(builder.truncate("éàü") == "éàü")
        #expect(builder.truncate("éàüö") == "éàü...")
        #expect(builder.truncate("नमस्ते") == "नमस...")  // 6 scalars, but only 3 characters
        // Characters outside the BMP count as one scalar each, though they're two UTF-16 units.
        #expect(builder.truncate(String(repeating: "\u{1F600}", count: 4)) == String(repeating: "\u{1F600}", count: 3) + "...")
    }

    @Test func preserveNumbersAddsTheNumbersDirective() {
        let enIt = Direction(source: .english, target: .italian)
        #expect(PromptBuilder(preserveNumbers: true).build(context: [], direction: enIt).system == Self.systemEnItNumbers)
    }

    @Test func preserveNumbersIsOffByDefaultAndLeavesTheUserPromptAlone() {
        #expect(!PromptBuilder().build(context: [], direction: enEs).system.contains("NUMBERS"))
        #expect(PromptBuilder(preserveNumbers: true).build(context: [], direction: enEs).user == Self.userEnEsNoContext)
    }
}
