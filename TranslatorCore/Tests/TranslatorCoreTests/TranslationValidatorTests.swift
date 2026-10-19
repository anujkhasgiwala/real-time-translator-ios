import Testing
import TranslatorCore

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
        // "धन्यवाद" is 7 scalars but 4 characters: 2/7 = 0.29 is invalid, as in the svc.
        #expect(!validator.isValid(source: "धन्यवाद", target: "ok"))
        // 8 scalars but 16 UTF-16 units: 8/2 = 4.0 is valid, as in the svc.
        #expect(validator.isValid(source: "ab", target: String(repeating: "\u{1F600}", count: 8)))
    }

    @Test func customRefusalPatternsMatchCaseInsensitively() {
        let validator = TranslationValidator(refusalPatterns: ["NO PUEDO"])
        #expect(!validator.isValid(source: "I can not do it", target: "No puedo hacerlo"))
    }

    @Test func surroundingWhitespaceDoesNotCountTowardTheRatio() {
        // "Hi" vs 14 scalars = 7.0, invalid. Counting the spaces would give 0.64.
        #expect(!validator.isValid(source: "Hi" + String(repeating: " ", count: 20), target: "Hola amigo mío"))
    }

    @Test func refusalsAreMatchedByCodePointLikeTheService() {
        // A combining accent after "puedo" doesn't hide the refusal.
        #expect(!validator.isValid(source: "I can not do that", target: "No puedo\u{301} hacerlo"))
    }
}
