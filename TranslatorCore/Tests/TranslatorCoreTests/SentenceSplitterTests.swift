import Testing
@testable import TranslatorCore

@Suite struct SentenceSplitterTests {
    @Test func splitsAfterTerminatorsFollowedByWhitespace() {
        #expect(SentenceSplitter.split("uno. dos. tres.") == ["uno.", "dos.", "tres."])
        #expect(SentenceSplitter.split("Hola! ¿Cómo estás? Bien.") == ["Hola!", "¿Cómo estás?", "Bien."])
    }

    @Test func keepsTextWithoutTerminatorsWhole() {
        #expect(SentenceSplitter.split("hola amigo") == ["hola amigo"])
    }

    @Test func collapsesWhitespaceRunsAtBoundaries() {
        #expect(SentenceSplitter.split("One.  \n Two.") == ["One.", "Two."])
    }

    @Test func doesNotSplitInsideNumbers() {
        #expect(SentenceSplitter.split("3.5 apples. Yes") == ["3.5 apples.", "Yes"])
    }

    @Test func splitsOnTheHindiDanda() {
        #expect(SentenceSplitter.split("नमस्ते। आप कैसे हैं?") == ["नमस्ते।", "आप कैसे हैं?"])
    }

    @Test func trimsAndDropsEmptyPieces() {
        #expect(SentenceSplitter.split("  Hi.  ") == ["Hi."])
        #expect(SentenceSplitter.split("   ").isEmpty)
        #expect(SentenceSplitter.split("").isEmpty)
    }
}
