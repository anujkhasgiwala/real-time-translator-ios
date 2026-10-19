import Testing
import TranslatorCore

@Suite struct TranslationParserTests {
    @Test func parsesTheTwoLineFormat() throws {
        let parsed = try TranslationParser.parse("English: Nice to meet you\nSpanish: Mucho gusto")
        #expect(parsed == ParsedTranslation(source: "Nice to meet you", target: "Mucho gusto"))
    }

    @Test func parsesTheFormatThePromptAsksForInEveryDirection() throws {
        for source in Language.allCases {
            for target in Language.allCases where target != source {
                let system = PromptBuilder().build(context: [], direction: Direction(source: source, target: target)).system
                #expect(system.contains("\(source.rawValue): <verbatim transcript of the audio>"))
                #expect(system.contains("\(target.rawValue): <natural, idiomatic translation>"))
                let parsed = try TranslationParser.parse("\(source.rawValue): one two\n\(target.rawValue): uno dos")
                #expect(parsed == ParsedTranslation(source: "one two", target: "uno dos"))
            }
        }
    }

    @Test func acceptsABareSourceLine() throws {
        let parsed = try TranslationParser.parse("Nice to meet you\nSpanish: Mucho gusto")
        #expect(parsed == ParsedTranslation(source: "Nice to meet you", target: "Mucho gusto"))
    }

    @Test func acceptsQualifiedLabels() throws {
        let parsed = try TranslationParser.parse("English (US): Hi there\nSpanish: Hola")
        #expect(parsed == ParsedTranslation(source: "Hi there", target: "Hola"))
    }

    @Test func joinsAMultiLineTranscript() throws {
        let parsed = try TranslationParser.parse("Hello there.\nHow are you?\nSpanish: Hola. ¿Cómo estás?")
        #expect(parsed == ParsedTranslation(source: "Hello there. How are you?", target: "Hola. ¿Cómo estás?"))
    }

    @Test func ignoresBlankLinesAndSurroundingWhitespace() throws {
        let parsed = try TranslationParser.parse("\n\n  English:  Hi  \n\nSpanish:   Hola \n")
        #expect(parsed == ParsedTranslation(source: "Hi", target: "Hola"))
    }

    @Test func handlesNonLatinTargets() throws {
        let parsed = try TranslationParser.parse("English: Thank you\nHindi: धन्यवाद")
        #expect(parsed == ParsedTranslation(source: "Thank you", target: "धन्यवाद"))
    }

    @Test func emptyOutputIsAnError() {
        #expect(throws: TranslationParseError.emptyOutput) { try TranslationParser.parse("") }
        #expect(throws: TranslationParseError.emptyOutput) { try TranslationParser.parse("  \n \n") }
    }

    @Test func outputWithoutALabelIsAnError() {
        #expect(throws: TranslationParseError.noLabeledLine) { try TranslationParser.parse("just some words") }
    }

    @Test func anEmptyLastLabelIsAnError() {
        #expect(throws: TranslationParseError.noLabeledLine) { try TranslationParser.parse("English: Hi\nSpanish:") }
    }

    @Test func aTranslationWithoutTranscriptIsAnError() {
        #expect(throws: TranslationParseError.emptySource) { try TranslationParser.parse("Spanish: Hola") }
    }

    @Test func acceptsWindowsLineEndings() throws {
        let parsed = try TranslationParser.parse("English: Hi\r\nSpanish: Hola\r\n")
        #expect(parsed == ParsedTranslation(source: "Hi", target: "Hola"))
    }

    @Test func keepsColonsInsideTheText() throws {
        let parsed = try TranslationParser.parse("English: See you at 10:30\nSpanish: Nos vemos a las 10:30")
        #expect(parsed == ParsedTranslation(source: "See you at 10:30", target: "Nos vemos a las 10:30"))
    }
}
