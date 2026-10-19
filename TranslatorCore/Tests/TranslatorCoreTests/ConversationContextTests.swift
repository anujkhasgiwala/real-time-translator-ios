import Testing
import TranslatorCore

@Suite struct ConversationContextTests {
    let enEs = Direction(source: .english, target: .spanish)
    let esEn = Direction(source: .spanish, target: .english)

    @Test func startsEmpty() {
        #expect(ConversationContext().phrases(for: enEs).isEmpty)
    }

    @Test func defaultSizeMatchesTheService() {
        #expect(ConversationContext().maxPhrases == 10)
    }

    @Test func evictsExactlyTheOldestPhraseOnceOverTheLimit() {
        var context = ConversationContext(maxPhrases: 3)
        for i in 1...6 {
            context.append(Phrase(sourceText: "s\(i)", targetText: "t\(i)"), for: enEs)
            let window = context.phrases(for: enEs).map(\.sourceText)
            #expect(window == (max(1, i - 2)...i).map { "s\($0)" })
        }
    }

    @Test func keepsDirectionsSeparate() {
        var context = ConversationContext()
        context.append(Phrase(sourceText: "Hello", targetText: "Hola"), for: enEs)
        #expect(context.phrases(for: esEn).isEmpty)
        #expect(context.phrases(for: enEs) == [Phrase(sourceText: "Hello", targetText: "Hola")])
    }

    @Test func removeAllForgetsEveryDirection() {
        var context = ConversationContext()
        context.append(Phrase(sourceText: "Hello", targetText: "Hola"), for: enEs)
        context.append(Phrase(sourceText: "Hola", targetText: "Hello"), for: esEn)
        context.removeAll()
        #expect(context.phrases(for: enEs).isEmpty)
        #expect(context.phrases(for: esEn).isEmpty)
    }
}
