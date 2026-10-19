import Testing
@testable import TranslatorCore

@Suite struct ConversationContextTests {
    let enEs = Direction(source: .english, target: .spanish)
    let esEn = Direction(source: .spanish, target: .english)

    @Test func startsEmpty() {
        #expect(ConversationContext().phrases(for: enEs).isEmpty)
    }

    @Test func defaultSizeMatchesTheService() {
        #expect(ConversationContext().maxPhrases == 10)
    }

    @Test func keepsOnlyTheMostRecentPhrases() {
        var context = ConversationContext(maxPhrases: 10)
        for i in 1...12 {
            context.append(Phrase(sourceText: "s\(i)", targetText: "t\(i)"), for: enEs)
        }
        let phrases = context.phrases(for: enEs)
        #expect(phrases.count == 10)
        #expect(phrases.first == Phrase(sourceText: "s3", targetText: "t3"))
        #expect(phrases.last == Phrase(sourceText: "s12", targetText: "t12"))
    }

    @Test func keepsDirectionsSeparate() {
        var context = ConversationContext()
        context.append(Phrase(sourceText: "Hello", targetText: "Hola"), for: enEs)
        #expect(context.phrases(for: esEn).isEmpty)
        #expect(context.phrases(for: enEs) == [Phrase(sourceText: "Hello", targetText: "Hola")])
    }

    @Test func removeAllForgetsEverything() {
        var context = ConversationContext()
        context.append(Phrase(sourceText: "Hello", targetText: "Hola"), for: enEs)
        context.removeAll()
        #expect(context.phrases(for: enEs).isEmpty)
    }
}
