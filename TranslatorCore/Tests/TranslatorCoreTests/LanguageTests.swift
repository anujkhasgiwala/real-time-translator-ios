import Testing
@testable import TranslatorCore

@Suite struct LanguageTests {
    @Test func supportsTheServiceLanguagesInOrder() {
        #expect(Language.allCases.map(\.rawValue) == ["English", "Spanish", "Hindi", "French", "Italian"])
    }

    @Test func dialectHintsMatchTheService() {
        #expect(Language.english.dialectHint == "American English")
        #expect(Language.spanish.dialectHint == "Latin American Spanish")
        #expect(Language.hindi.dialectHint == "Hindi")
        #expect(Language.french.dialectHint == "French")
        #expect(Language.italian.dialectHint == "Italian")
    }

    @Test func directionsAreValues() {
        #expect(Direction(source: .english, target: .spanish) == Direction(source: .english, target: .spanish))
        #expect(Direction(source: .english, target: .spanish) != Direction(source: .spanish, target: .english))
    }
}
