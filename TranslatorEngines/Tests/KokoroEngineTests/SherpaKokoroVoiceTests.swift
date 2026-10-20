import Foundation
import ModelStore
import Testing
import TranslatorCore
@testable import KokoroEngine

/// What `init` checks before it hands the files to sherpa-onnx: that each exists at its
/// pinned size. That catches missing and truncated files and nothing else. The files here
/// are zero-filled, so a right-sized one passes; telling it from the real file takes the
/// SHA-256 check in `ModelStore`.
@Suite final class KokoroFileCheckTests {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("KokoroFileCheckTests-\(UUID().uuidString)")

    init() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    /// Swift Testing makes a new instance for each test and releases it when the test ends.
    deinit {
        try? FileManager.default.removeItem(at: directory)
    }

    /// A sparse file of the given size, so the real sizes cost no disk space.
    @discardableResult
    func makeFile(_ name: String, size: Int64, in folder: URL? = nil) throws -> URL {
        let folder = folder ?? directory
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(name)
        FileManager.default.createFile(atPath: url.path, contents: nil)
        let handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: UInt64(size))
        try handle.close()
        return url
    }

    func makeLink(_ name: String, to target: URL) throws {
        try FileManager.default.createSymbolicLink(at: directory.appendingPathComponent(name), withDestinationURL: target)
    }

    @Test func voicesMatchTheWebApp() {
        let voices = SherpaKokoroVoice.voices
        #expect(voices.count == Language.allCases.count)
        #expect(voices[.english] == .init(language: "en-us", speaker: 3))
        #expect(voices[.spanish] == .init(language: "es", speaker: 28))
        #expect(voices[.french] == .init(language: "fr", speaker: 30))
        #expect(voices[.hindi] == .init(language: "hi", speaker: 31))
        #expect(voices[.italian] == .init(language: "it", speaker: 35))
    }

    @Test func aLanguageWithoutAVoiceIsNamed() throws {
        let english = try #require(SherpaKokoroVoice.voices[.english])
        #expect(try SherpaKokoroVoice.voice(for: .english, in: [.english: english]) == english)
        #expect(throws: KokoroError.noVoice(.hindi)) {
            try SherpaKokoroVoice.voice(for: .hindi, in: [.english: english])
        }
    }

    @Test func aMissingModelFileIsReportedByName() {
        #expect(throws: KokoroError.missingFile("model.onnx")) {
            try SherpaKokoroVoice(modelDirectory: directory, espeakData: directory)
        }
    }

    @Test func aTruncatedModelFileIsRejected() throws {
        try makeFile("model.onnx", size: 1_000)
        #expect(throws: KokoroError.wrongSize("model.onnx", expected: 325_560_556, actual: 1_000)) {
            try SherpaKokoroVoice(modelDirectory: directory, espeakData: directory)
        }
    }

    @Test func missingEspeakDataIsAnError() throws {
        // Zero-filled files of the right size get past the size check, to the espeak-ng one.
        for file in ModelCatalog.kokoro.files {
            try makeFile(file.name, size: file.size)
        }
        #expect(throws: KokoroError.missingFile("espeak-ng-data/phontab")) {
            try SherpaKokoroVoice(modelDirectory: directory, espeakData: directory.appendingPathComponent("espeak-ng-data"))
        }
    }

    /// sherpa-onnx follows links, so the size check must too: `attributesOfItem` alone
    /// measures the link itself, a few dozen bytes.
    @Test func linkedFilesAreMeasuredWhereTheyPointTo() throws {
        let elsewhere = directory.appendingPathComponent("elsewhere")
        for file in ModelCatalog.kokoro.files {
            try makeLink(file.name, to: makeFile(file.name, size: file.size, in: elsewhere))
        }
        #expect(throws: KokoroError.missingFile("espeak-ng-data/phontab")) {
            try SherpaKokoroVoice(modelDirectory: directory, espeakData: directory.appendingPathComponent("espeak-ng-data"))
        }
    }

    @Test func aLinkToAWrongSizedFileReportsThatFilesSize() throws {
        try makeLink("model.onnx", to: makeFile("model.onnx", size: 1_000, in: directory.appendingPathComponent("elsewhere")))
        #expect(throws: KokoroError.wrongSize("model.onnx", expected: 325_560_556, actual: 1_000)) {
            try SherpaKokoroVoice(modelDirectory: directory, espeakData: directory)
        }
    }

    @Test func aLinkToNowhereIsAMissingFile() throws {
        try makeLink("model.onnx", to: directory.appendingPathComponent("nowhere"))
        #expect(throws: KokoroError.missingFile("model.onnx")) {
            try SherpaKokoroVoice(modelDirectory: directory, espeakData: directory)
        }
    }
}

/// The splitting that keeps run-on text under sherpa-onnx's chunk limit. No model needed.
@Suite struct TextPieceTests {
    static let limit = SherpaKokoroVoice.maxPieceWeight
    static let digitWeight = SherpaKokoroVoice.digitWeight

    /// Long texts of the kinds the limit has to hold for.
    static let longTexts: [(name: String, text: String)] = [
        ("run-on Spanish", RunOn.spanish),
        ("clauses", Array(repeating: "first we walk to the station, then we take the train; after that: a short bus ride", count: 4)
            .joined(separator: ", ")),
        ("Hindi", Array(repeating: "क्या आप मेरा होटल ढूँढने में मेरी मदद कर सकते हैं", count: 10).joined(separator: " ")),
        ("whitespace runs", Array(repeating: "palabra", count: 60).joined(separator: " \n\t  ")),
        ("digits with spaces", Array(repeating: "1234567890", count: 30).joined(separator: " ")),
        ("digits and a word", Array(repeating: RunOn.digitsAndAWord, count: 3).joined(separator: " ")),
        ("emoji", Array(repeating: "\u{1F642}", count: 30).joined(separator: " ")),
        ("symbols", Array(repeating: "50% off @ AT&T", count: 20).joined(separator: " ")),
        ("another script", Array(repeating: "Привет мир как дела", count: 20).joined(separator: " ")),
        ("Ethiopic", Array(repeating: "አማርኛ ቋንቋ", count: 20).joined(separator: " ")),
        ("snoring", RunOn.snoring),
        ("hmm shhh", Array(repeating: "hmm shhh brrr pfff grrr", count: 12).joined(separator: " ")),
        ("initialisms", Array(repeating: "FBI CIA NSA DEA ATF IRS EPA FDA CDC NIH", count: 6).joined(separator: " ")),
        ("urls", Array(repeating: "www.wwf.org", count: 20).joined(separator: " ")),
        ("padded", "   " + RunOn.spanish + "  \n "),
        ("digits without spaces", String(repeating: "1234567890", count: 20)),
        ("one long word", String(repeating: "x", count: 400)),
        ("one long word with vowels", String(repeating: "ab", count: 200)),
        ("combining marks", String(repeating: "e\u{301}", count: 400)),
    ]

    func pieces(_ text: String, limit: Int = TextPieceTests.limit) -> [String] {
        SherpaKokoroVoice.pieces(of: text, limit: limit)
    }

    func weight(_ text: String) -> Int {
        SherpaKokoroVoice.weightedLength(of: text)
    }

    @Test func shortTextIsOnePieceAndUnchanged() {
        for text in ["", " ", "  Pouvez-vous m'aider à trouver mon hôtel ?  ", String(repeating: "a", count: Self.limit)] {
            #expect(pieces(text) == [text])
        }
    }

    @Test func textOneUnitOverTheLimitIsSplit() {
        let text = Array(repeating: "a", count: (Self.limit + 2) / 2).joined(separator: " ")  // 251 characters
        #expect(weight(text) == Self.limit + 1)
        let result = pieces(text)
        #expect(result.count == 2)
        #expect(result.allSatisfy { weight($0) <= Self.limit })
    }

    @Test func aLatinSentenceOf240CharactersIsNotSplit() {
        let phrase = "Cuando llegues a la estación, gira a la izquierda; el hotel es el tercer edificio, justo después de la panadería: "
        let sentence = String(Array(repeating: phrase, count: 3).joined().prefix(240))
        #expect(sentence.count == 240)
        #expect(pieces(sentence) == [sentence])
    }

    /// espeak-ng spells out a word with no vowel, letter by letter, so each letter costs 4
    /// tokens or more instead of one. "zzz" 32 times is 127 characters and, in Spanish, 511
    /// tokens, which ended the process while it weighed 127.
    @Test func snoringIsSplit() {
        #expect(RunOn.snoring.count == 127)
        let result = pieces(RunOn.snoring)
        #expect(result.count > 1)
        #expect(result.allSatisfy { weight($0) <= Self.limit })
        #expect(result.map { $0.split(separator: " ").count } == [8, 8, 8, 8])
    }

    @Test func aLatinWordWithoutAVowelIsSpelledOut() {
        for word in ["zzz", "hmm", "shhh", "brrr", "pfff", "www", "x", "Q", "km", "Mr", "pst"] {
            #expect(weight(word) == 10 * word.count, "\(word)")
        }
        // Y counts as a vowel.
        for word in ["my", "why", "try", "sky", "gym", "y", "Y"] {
            #expect(weight(word) == word.count, "\(word)")
        }
    }

    @Test func aWordInCapitalsIsSpelledOutFromTwoLetters() {
        for word in ["FBI", "OK", "USA", "NASA", "XVIII", "ATENCIÓN"] {
            #expect(weight(word) == 10 * word.count, "\(word)")
        }
        for word in ["I", "A", "Á", "Nasa", "McDonald"] {
            #expect(weight(word) == word.count, "\(word)")
        }
    }

    @Test func aWordWithADigitIsSpelledOut() {
        // The letters weigh 10 and the digits keep their own weight.
        let digit = Self.digitWeight
        #expect(weight("mp3") == 20 + digit)
        #expect(weight("B2B") == 20 + digit)
        #expect(weight("1st") == 20 + digit)
        #expect(weight("H2O") == 20 + digit)
        #expect(weight("4K") == 10 + digit)
        #expect(weight("COVID19") == 50 + 2 * digit)
        #expect(weight("1º") == 10 + digit)
        #expect(weight("2026") == 4 * digit)
    }

    /// Spanish, French and Italian words get their vowel from an accent as often as from a
    /// letter: "más", "tú", "sí", "là", "dès".
    @Test func accentedVowelsAreVowels() {
        for word in ["más", "tú", "sí", "él", "là", "dès", "né", "mà", "ùn", "œ", "æ", "ø"] {
            #expect(weight(word) == word.count, "\(word)")
        }
        #expect(weight("ma\u{301}s") == 3)
    }

    /// An apostrophe is part of the word it's in, so "l'hôtel" has the vowels of "hôtel".
    @Test func anApostropheStaysInTheWord() {
        for word in ["l'hôtel", "c'est", "qu'il", "d'ici", "po'", "can't", "it's", "I'd", "dell’albergo"] {
            #expect(weight(word) == word.count, "\(word)")
        }
    }

    /// Ordinary text weighs one a character, so it's split just where it was: the vowels of
    /// Spanish, French, Italian and English decide.
    @Test func ordinarySentencesWeighOnePerCharacter() {
        let sentences = [
            "¿Me puedes ayudar a encontrar mi hotel?",
            "El sol y la luna brillan por la mañana y por la noche, ¿verdad?",
            "Pouvez-vous m'aider à trouver mon hôtel près de la gare ?",
            "L'hôtel est là-bas, n'est-ce pas ? Ça ne coûte pas cher, c'est très bien.",
            "Mi può aiutare a trovare il mio albergo? Più tardi, così, perché sì.",
            "Can you help me find my hotel? I can't find it, it's too far, isn't it?",
            "I'd like a coffee, please, and a glass of water for my daughter.",
        ]
        for sentence in sentences {
            #expect(weight(sentence) == sentence.count, "\(sentence)")
        }
    }

    /// The 50 fixtures are ordinary phrases, and so are the renderings of their numbers.
    @Test func noFixtureIsSplit() throws {
        let fixtures = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()  // KokoroEngineTests
            .deletingLastPathComponent()  // Tests
            .deletingLastPathComponent()  // TranslatorEngines
            .deletingLastPathComponent()  // repo root
            .appendingPathComponent("Fixtures/fixtures.json")
        let entries = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: fixtures)) as? [[String: Any]])
        #expect(entries.count == 50)
        for entry in entries {
            let texts = [entry["text"] as? String].compactMap { $0 } + (entry["numbers"] as? [String] ?? [])
            for text in texts {
                #expect(pieces(text) == [text], "\(entry["id"] ?? "?"): \(text)")
            }
        }
    }

    /// Digits are spoken as words, so a digit weighs many letters: 4 to 12 tokens each, and
    /// "7777777777" is 124 tokens in English. A piece holds 17 of them, not the 62 that 4 a
    /// digit would allow.
    @Test func aTwoHundredDigitStringSplitsInPiecesOfAtMost62Digits() {
        let digits = String(repeating: "1234567890", count: 20)
        let result = pieces(digits)
        #expect(result.allSatisfy { $0.count <= 62 })
        #expect(result.joined() == digits)
        let perPiece = Self.limit / Self.digitWeight
        #expect(result.dropLast().allSatisfy { $0.count == perPiece }, "\(result.map(\.count))")
        #expect(result.allSatisfy { weight($0) <= Self.limit })
    }

    /// 58 characters that end the process in one call, because English turns them into
    /// exactly 510 tokens. A limit that counted characters would let them through whole.
    @Test func digitsThatEndedTheProcessAreSplit() {
        #expect(RunOn.digitsAndAWord.count == 58)
        let result = pieces(RunOn.digitsAndAWord)
        #expect(result.count > 1)
        #expect(result.allSatisfy { weight($0) <= Self.limit })
        #expect(result.joined(separator: " ") == RunOn.digitsAndAWord)
    }

    /// A Devanagari letter weighs 3 and a space 1, so 119 characters are over the limit,
    /// though a Latin piece holds twice as many.
    @Test func aDevanagariStringSplitsByWeight() {
        let letters = String(repeating: "क", count: 100)
        let perPiece = Self.limit / SherpaKokoroVoice.devanagariWeight
        #expect(pieces(letters).map(\.count) == [perPiece, 100 - perPiece])

        let text = Array(repeating: "कखगघङ", count: 20).joined(separator: " ")
        #expect(text.count == 119)
        let result = pieces(text)
        #expect(result.count == 2, "\(result.map(\.count))")
        #expect(result.allSatisfy { weight($0) <= Self.limit })
        #expect(result.joined(separator: " ").split(separator: " ") == text.split(separator: " "))
    }

    @Test func aCharacterHeavierThanTheLimitIsAPieceOfItsOwn() {
        #expect(pieces("1 2 3", limit: Self.digitWeight - 1) == ["1", "2", "3"])
        #expect(pieces("12 34", limit: Self.digitWeight - 1) == ["1", "2", "3", "4"])
        #expect(pieces("a 7", limit: Self.digitWeight - 1) == ["a", "7"])
    }

    @Test func charactersAreWeighedByWhatTheyCost() {
        let latin: [Character] = [
            "a", "Z", "é", "ñ", "ç", "ß", "ő", "ª", "º", "e\u{301}", " ", "\n", "\t", ",", ";", ":", "?", "¿", "'", "-",
        ]
        for character in latin {
            #expect(SherpaKokoroVoice.baseWeight(of: character) == 1, "\(character.unicodeScalars.map(\.value))")
        }
        // Measured in the token log of the five voices: Devanagari costs up to 3 tokens a
        // character, a digit up to 12.4, a symbol up to 20, a letter of another script up to
        // 36 (Ethiopic) and an emoji up to 62. Each weighs at least that.
        for letter: Character in ["क", "ह", "अ", "को", "है"] {
            #expect(SherpaKokoroVoice.baseWeight(of: letter) == 3, "\(letter.unicodeScalars.map(\.value))")
        }
        for digit in "0123456789७" {
            #expect(SherpaKokoroVoice.baseWeight(of: digit) >= 13, "\(digit)")
        }
        for letter: Character in ["Я", "Ω", "ש", "م", "あ", "한", "ก", "አ", "ⴰ"] {
            #expect(SherpaKokoroVoice.baseWeight(of: letter) >= 36, "\(letter.unicodeScalars.map(\.value))")
        }
        for symbol: Character in ["%", "@", "&", "+", "$", "€", "©", "™", "→", "±", "/"] {
            #expect(SherpaKokoroVoice.baseWeight(of: symbol) >= 20, "\(symbol.unicodeScalars.map(\.value))")
        }
        let emoji: [Character] = [
            "\u{1F642}", "\u{1F60D}", "\u{2705}", "\u{2B50}", "\u{1F1FA}\u{1F1F8}", "\u{1F44D}\u{1F3FD}",
            "\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}\u{200D}\u{1F466}",
        ]
        for character in emoji {
            #expect(SherpaKokoroVoice.baseWeight(of: character) >= 62, "\(character.unicodeScalars.map(\.value))")
        }
    }

    /// The voice spells out a letter of a script it doesn't speak, up to 36 tokens each.
    @Test func lettersOfAnotherScriptSplitSmall() {
        let letters = String(repeating: "я", count: 100)
        let perPiece = Self.limit / SherpaKokoroVoice.otherWeight
        #expect(pieces(letters).dropLast().allSatisfy { $0.count == perPiece }, "\(pieces(letters).map(\.count))")
    }

    @Test func noPieceIsOverTheLimit() {
        for (name, text) in Self.longTexts {
            // A character heavier than the limit is a piece of its own, which another test covers.
            let heaviest = SherpaKokoroVoice.weights(of: Array(text)).max() ?? 0
            for limit in [Self.limit, 100, 40, 30] where limit >= heaviest {
                let result = pieces(text, limit: limit)
                #expect(result.count > 1, "\(name), limit \(limit)")
                #expect(result.allSatisfy { weight($0) <= limit }, "\(name), limit \(limit): \(result.map(weight))")
            }
        }
    }

    @Test func noPieceIsEmptyOrPadded() {
        for (name, text) in Self.longTexts {
            for limit in [Self.limit, 40, 7] {
                let result = pieces(text, limit: limit)
                #expect(result.allSatisfy { !$0.isEmpty }, "\(name), limit \(limit)")
                #expect(
                    result.allSatisfy { $0.first?.isWhitespace == false && $0.last?.isWhitespace == false },
                    "\(name), limit \(limit)"
                )
            }
        }
    }

    @Test func textThatIsOnlyWhitespaceHasNothingToSay() {
        #expect(pieces(String(repeating: " \n", count: Self.limit)).isEmpty)
    }

    @Test func piecesJoinedWithSpacesGiveBackTheWords() {
        for (name, text) in Self.longTexts {
            let words = text.split(whereSeparator: \.isWhitespace)
            // A word that's heavier than the limit is cut in two, and then it isn't the same word.
            let heaviestWord = words.map { weight(String($0)) }.max() ?? 0
            for limit in [Self.limit, 150] where limit >= heaviestWord {
                let joined = pieces(text, limit: limit).joined(separator: " ").split(whereSeparator: \.isWhitespace)
                #expect(joined == words, "\(name), limit \(limit)")
            }
        }
    }

    @Test func aClauseEndsAPieceAndKeepsItsPunctuation() {
        // Spaces alone would end the first piece after "gamma".
        #expect(pieces("alpha beta, gamma delta epsilon zeta eta theta", limit: 20)
            == ["alpha beta,", "gamma delta epsilon", "zeta eta theta"])
        #expect(pieces("one; two: three", limit: 8) == ["one;", "two:", "three"])
    }

    @Test func theLastClauseThatFitsEndsThePiece() {
        #expect(pieces("one, two, three, four, five, six", limit: 20) == ["one, two, three,", "four, five, six"])
    }

    @Test func punctuationInsideAWordIsNotAClause() {
        // The limits are the weight of "see you at 10:30" and of "it costs 1,000": four digits
        // and eleven or ten letters, spaces and marks.
        #expect(pieces("see you at 10:30 tomorrow", limit: 12 + 4 * Self.digitWeight) == ["see you at 10:30", "tomorrow"])
        #expect(pieces("it costs 1,000 euros here", limit: 10 + 4 * Self.digitWeight) == ["it costs 1,000", "euros here"])
    }

    @Test func aVeryLongWordIsCutAtTheLimit() {
        let word = String(repeating: "ab", count: 200)
        #expect(pieces(word).map(\.count) == [Self.limit, 400 - Self.limit])
        #expect(pieces(word).joined() == word)
        #expect(pieces("short \(word) tail").map(\.count) == [5, Self.limit, 400 - Self.limit + 5])
    }

    /// espeak-ng stops at about 190 tokens in one word, so cutting one is a safe choice,
    /// but each of its letters is spelled out, and so it weighs 10 a letter.
    @Test func aLongWordWithoutAVowelIsCutIntoSmallPieces() {
        let word = String(repeating: "x", count: 400)
        let result = pieces(word)
        let perPiece = Self.limit / SherpaKokoroVoice.spelledLetterWeight
        #expect(result.dropLast().allSatisfy { $0.count == perPiece }, "\(result.map(\.count))")
        #expect(result.joined() == word)
    }

    @Test func aWordIsCutBetweenWholeCharactersNotInsideOne() {
        let word = String(repeating: "e\u{301}", count: 400)  // two scalars each, one character
        let result = pieces(word)
        #expect(result.map(\.count) == [Self.limit, 400 - Self.limit])
        #expect(result.joined() == word)
    }
}

/// Real Kokoro. These run only when KOKORO_DIR holds model.onnx, voices.bin,
/// tokens.txt and espeak-ng-data/, the layout `scripts/fetch-kokoro.sh <dir>` makes:
///
///     KOKORO_DIR=~/models/kokoro scripts/test-engines.sh
@Suite(.serialized, .timeLimit(.minutes(1)), .enabled(if: RealKokoro.directory != nil, "set KOKORO_DIR to the Kokoro files"))
struct SherpaKokoroVoiceTests {
    @Test func speaksEveryLanguage() async throws {
        let voice = try RealKokoro.shared()
        let sentences: [(Language, String)] = [
            (.english, "Can you help me find my hotel?"),
            (.spanish, "¿Me puedes ayudar a encontrar mi hotel?"),
            (.french, "Pouvez-vous m'aider à trouver mon hôtel ?"),
            (.hindi, "क्या आप मेरा होटल ढूँढने में मेरी मदद कर सकते हैं?"),
            (.italian, "Mi può aiutare a trovare il mio hotel?"),
        ]
        for (language, text) in sentences {
            let audio = try await voice.synthesize(text, language: language)
            #expect(audio.sampleRate == 24_000)
            #expect(audio.durationSeconds > 0.5 && audio.durationSeconds < 10, "\(language): \(audio.durationSeconds) s")
        }
    }

    /// The unit tests cover the size check on links. This loads the engine through them too.
    @Test func aDirectoryOfLinksLoadsAndSpeaks() async throws {
        let real = try #require(RealKokoro.directory)
        let links = FileManager.default.temporaryDirectory
            .appendingPathComponent("SherpaKokoroVoiceTests-links-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: links) }
        try FileManager.default.createDirectory(at: links, withIntermediateDirectories: true)
        for file in ModelCatalog.kokoro.files {
            try FileManager.default.createSymbolicLink(
                at: links.appendingPathComponent(file.name),
                withDestinationURL: real.appendingPathComponent(file.name)
            )
        }
        let voice = try SherpaKokoroVoice(modelDirectory: links, espeakData: real.appendingPathComponent("espeak-ng-data"))
        let audio = try await voice.synthesize("Hello there.", language: .english)
        #expect(audio.sampleRate == 24_000)
        #expect(audio.durationSeconds > 0.3, "\(audio)")
    }

    /// `extra["lang"]` picks the espeak-ng language of each call. Had it not reached
    /// sherpa-onnx, both calls would use the engine's own "en-us". Kokoro's length isn't
    /// exact, though: two identical calls differ by around a hundred samples. So the test
    /// asks for a real gap, and this pair is about 6,000 samples apart.
    @Test func theEspeakLanguageReachesSherpa() async throws {
        let voice = try RealKokoro.shared()
        let text = "¿Me puedes ayudar a encontrar mi hotel?"
        let spanish = try await voice.synthesize(text, voice: .init(language: "es", speaker: 28))
        let english = try await voice.synthesize(text, voice: .init(language: "en-us", speaker: 28))
        #expect(abs(spanish.samples.count - english.samples.count) > 2_000, "es: \(spanish), en-us: \(english)")
    }

    /// One call of this text ended the process: sherpa-onnx 1.13.8 logged "Bad things
    /// happened! 510 vs 510" and exited. If this test dies instead of failing, that's back.
    @Test func aRunOnSentenceIsSpokenNotFatal() async throws {
        #expect(RunOn.spanish.count == 465)
        let voice = try RealKokoro.shared()
        let audio = try await voice.synthesize(RunOn.spanish, language: .spanish)
        #expect(audio.sampleRate == 24_000)
        #expect(audio.durationSeconds > 15 && audio.durationSeconds < 40, "\(audio)")
    }

    /// 58 characters that ended the process too: English turns them into 510 tokens, a chunk
    /// of 509 and a tail of one that sherpa-onnx merges back, which is one token too many.
    /// A limit that counted characters let them through whole.
    @Test func digitsThatLandOnTheMergeLimitAreSpokenNotFatal() async throws {
        let voice = try RealKokoro.shared()
        let audio = try await voice.synthesize(RunOn.digitsAndAWord, language: .english)
        #expect(audio.sampleRate == 24_000)
        #expect(audio.durationSeconds > 15 && audio.durationSeconds < 40, "\(audio)")
    }

    /// 40 digits are about 420 tokens and 20 seconds of speech, in four pieces. More digits
    /// would only make this the longest test: 300 take 79 seconds.
    @Test func aLongDigitRunIsSpokenNotFatal() async throws {
        #expect(SherpaKokoroVoice.pieces(of: RunOn.digits).count >= 3)
        let voice = try RealKokoro.shared()
        let audio = try await voice.synthesize(RunOn.digits, language: .english)
        #expect(audio.sampleRate == 24_000)
        #expect(audio.durationSeconds > 10 && audio.durationSeconds < 40, "\(audio)")
    }

    @Test func callsAtTheSameTimeBothFinish() async throws {
        let voice = try RealKokoro.shared()
        async let english = voice.synthesize("Hello there.", language: .english)
        async let spanish = voice.synthesize("Hola, ¿qué tal?", language: .spanish)
        let (first, second) = try await (english, spanish)
        #expect(!first.samples.isEmpty)
        #expect(!second.samples.isEmpty)
    }
}

/// Texts that end the process when sherpa-onnx 1.13.8 gets them in one call.
enum RunOn {
    /// 107 words and then " a a": 465 characters with no `.!?`.
    static let spanish: String = {
        let phrase = "el sol sale por la mañana y la luna brilla de noche"
        let words = Array(repeating: phrase, count: 9).joined(separator: " ").split(separator: " ")
        return words.prefix(107).joined(separator: " ") + " a a"
    }()

    /// "zzz" 32 times: 127 characters that Spanish turns into 511 tokens. A word with no
    /// vowel is spelled out, and 31 of them are fine.
    static let snoring = Array(repeating: "zzz", count: 32).joined(separator: " ")

    /// Four numbers of ten digits, one of eight and a word: 58 characters that English
    /// turns into exactly 510 tokens.
    static let digitsAndAWord = "1234567890 1234567890 1234567890 1234567890 12345678 dolla"

    /// 40 digits in groups of ten, which is four pieces. Not a trap by itself, but a run of
    /// numbers long enough to need several.
    static let digits = Array(repeating: "1234567890", count: 4).joined(separator: " ")
}

enum RealKokoro {
    static let directory: URL? = ProcessInfo.processInfo.environment["KOKORO_DIR"]
        .map { URL(fileURLWithPath: NSString(string: $0).expandingTildeInPath) }

    /// A voice of its own, for the tests of `init`. Every voice loads its own copy of the
    /// model, about 330 MB.
    static func load() throws -> SherpaKokoroVoice {
        let directory = try #require(directory)
        return try SherpaKokoroVoice(modelDirectory: directory, espeakData: directory.appendingPathComponent("espeak-ng-data"))
    }

    /// The one voice that the tests share when all they need is a voice that works. The app
    /// makes one and shares it too.
    static func shared() throws -> SherpaKokoroVoice {
        try sharedVoice.get()
    }

    private static let sharedVoice = Result { try load() }
}
