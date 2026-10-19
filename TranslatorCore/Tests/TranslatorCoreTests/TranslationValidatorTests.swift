import Testing
@testable import TranslatorCore

@Suite struct TranslationValidatorTests {
    let validator = TranslationValidator()

    @Test func acceptsANormalTranslation() {
        #expect(validator.isValid(source: "Nice to meet you", target: "Mucho gusto"))
    }

    @Test func rejectsEmptySides() {
        #expect(!validator.isValid(source: "", target: "Hola"))
        #expect(!validator.isValid(source: "Hello", target: "   "))
    }

    @Test func rejectsLengthRatiosOutsideTheServiceBounds() {
        #expect(!validator.isValid(source: String(repeating: "x", count: 20), target: "a"))   // 0.05
        #expect(!validator.isValid(source: "Hi", target: "Hola amigo mío"))                     // 7.0
    }

    @Test func boundsAreInclusive() {
        #expect(validator.isValid(source: String(repeating: "x", count: 10), target: "abc"))  // 0.3
        #expect(validator.isValid(source: "ab", target: "abcdefgh"))                           // 4.0
    }

    @Test func rejectsRefusalsCaseInsensitively() {
        #expect(!validator.isValid(source: "Translate this sentence", target: "I cannot translate that"))
        #expect(!validator.isValid(source: "Translate this sentence", target: "AS AN AI I won't"))
        #expect(!validator.isValid(source: "Translate this sentence", target: "No puedo hacer eso"))
        #expect(!validator.isValid(source: "Translate this sentence", target: "Sorry, I can't translate it"))
    }

    @Test func measuresLengthInUnicodeScalars() {
        // 3 scalars vs 10 scalars = 0.3, at the inclusive bound.
        #expect(validator.isValid(source: String(repeating: "é", count: 10), target: "ñañ"))
    }
}
