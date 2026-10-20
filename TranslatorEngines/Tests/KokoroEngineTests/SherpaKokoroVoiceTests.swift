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
    static let limit = SherpaKokoroVoice.maxPieceLength

    /// Long texts of the kinds the limit has to hold for.
    static let longTexts: [(name: String, text: String)] = [
        ("run-on Spanish", RunOn.spanish),
        ("clauses", Array(repeating: "first we walk to the station, then we take the train; after that: a short bus ride", count: 4)
            .joined(separator: ", ")),
        ("Hindi", Array(repeating: "क्या आप मेरा होटल ढूँढने में मेरी मदद कर सकते हैं", count: 10).joined(separator: " ")),
        ("whitespace runs", Array(repeating: "palabra", count: 60).joined(separator: " \n\t  ")),
        ("digits", Array(repeating: "1234567890", count: 30).joined(separator: " ")),
        ("padded", "   " + RunOn.spanish + "  \n "),
        ("one long word", String(repeating: "x", count: 400)),
        ("combining marks", String(repeating: "e\u{301}", count: 400)),
    ]

    /// A word that's cut in two doesn't come back as the same words.
    static let withoutLongWords = longTexts.filter { $0.name != "one long word" && $0.name != "combining marks" }

    func pieces(_ text: String, limit: Int = TextPieceTests.limit) -> [String] {
        SherpaKokoroVoice.pieces(of: text, limit: limit)
    }

    @Test func shortTextIsOnePieceAndUnchanged() {
        for text in ["", " ", "  Pouvez-vous m'aider à trouver mon hôtel ?  ", String(repeating: "a", count: Self.limit)] {
            #expect(pieces(text) == [text])
        }
    }

    @Test func textOneCharacterOverTheLimitIsSplit() {
        let text = Array(repeating: "a", count: 76).joined(separator: " ")
        #expect(text.count == Self.limit + 1)
        let result = pieces(text)
        #expect(result.count == 2)
        #expect(result.allSatisfy { $0.count <= Self.limit })
    }

    @Test func noPieceIsOverTheLimit() {
        for (name, text) in Self.longTexts {
            for limit in [Self.limit, 40, 7] {
                let result = pieces(text, limit: limit)
                #expect(result.count > 1, "\(name), limit \(limit)")
                #expect(result.allSatisfy { $0.count <= limit }, "\(name), limit \(limit): \(result.map(\.count))")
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
        for (name, text) in Self.withoutLongWords {
            for limit in [Self.limit, 40, 12] {
                let words = text.split(whereSeparator: \.isWhitespace)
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
        #expect(pieces("see you at 10:30 tomorrow", limit: 16) == ["see you at 10:30", "tomorrow"])
        #expect(pieces("it costs 1,000 euros here", limit: 16) == ["it costs 1,000", "euros here"])
    }

    @Test func aVeryLongWordIsCutAtTheLimit() {
        let word = String(repeating: "x", count: 400)
        #expect(pieces(word).map(\.count) == [150, 150, 100])
        #expect(pieces(word).joined() == word)
        #expect(pieces("short \(word) tail").map(\.count) == [5, 150, 150, 105])
    }

    @Test func aWordIsCutBetweenWholeCharactersNotInsideOne() {
        let word = String(repeating: "e\u{301}", count: 400)  // two scalars each, one character
        let result = pieces(word)
        #expect(result.map(\.count) == [150, 150, 100])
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
        let voice = try RealKokoro.load()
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
        let voice = try RealKokoro.load()
        let text = "¿Me puedes ayudar a encontrar mi hotel?"
        let spanish = try await voice.synthesize(text, voice: .init(language: "es", speaker: 28))
        let english = try await voice.synthesize(text, voice: .init(language: "en-us", speaker: 28))
        #expect(abs(spanish.samples.count - english.samples.count) > 2_000, "es: \(spanish), en-us: \(english)")
    }

    /// One call of this text ended the process: sherpa-onnx 1.13.8 logged "Bad things
    /// happened! 510 vs 510" and exited. If this test dies instead of failing, that's back.
    @Test func aRunOnSentenceIsSpokenNotFatal() async throws {
        #expect(RunOn.spanish.count == 465)
        let voice = try RealKokoro.load()
        let audio = try await voice.synthesize(RunOn.spanish, language: .spanish)
        #expect(audio.sampleRate == 24_000)
        #expect(audio.durationSeconds > 15 && audio.durationSeconds < 40, "\(audio)")
    }

    @Test func callsAtTheSameTimeBothFinish() async throws {
        let voice = try RealKokoro.load()
        async let english = voice.synthesize("Hello there.", language: .english)
        async let spanish = voice.synthesize("Hola, ¿qué tal?", language: .spanish)
        let (first, second) = try await (english, spanish)
        #expect(!first.samples.isEmpty)
        #expect(!second.samples.isEmpty)
    }
}

/// 107 words and then " a a": 465 characters with no `.!?`. In one call, sherpa-onnx
/// 1.13.8 ends the process on it.
enum RunOn {
    static let spanish: String = {
        let phrase = "el sol sale por la mañana y la luna brilla de noche"
        let words = Array(repeating: phrase, count: 9).joined(separator: " ").split(separator: " ")
        return words.prefix(107).joined(separator: " ") + " a a"
    }()
}

enum RealKokoro {
    static let directory: URL? = ProcessInfo.processInfo.environment["KOKORO_DIR"]
        .map { URL(fileURLWithPath: NSString(string: $0).expandingTildeInPath) }

    static func load() throws -> SherpaKokoroVoice {
        let directory = try #require(directory)
        return try SherpaKokoroVoice(modelDirectory: directory, espeakData: directory.appendingPathComponent("espeak-ng-data"))
    }
}
