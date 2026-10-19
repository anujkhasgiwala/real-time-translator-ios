import Foundation
import ModelStore
import Testing
import TranslatorCore
@testable import KokoroEngine

@Suite struct KokoroFileCheckTests {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("KokoroFileCheckTests-\(UUID().uuidString)")

    init() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    /// A sparse file of the given size, so the real sizes cost no disk space.
    func makeFile(_ name: String, size: Int64) throws {
        let url = directory.appendingPathComponent(name)
        FileManager.default.createFile(atPath: url.path, contents: nil)
        let handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: UInt64(size))
        try handle.close()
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

    @Test func aMissingModelFileIsAnErrorNotACrash() {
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
        for file in ModelCatalog.kokoro.files {
            try makeFile(file.name, size: file.size)
        }
        #expect(throws: KokoroError.missingFile("espeak-ng-data/phontab")) {
            try SherpaKokoroVoice(modelDirectory: directory, espeakData: directory.appendingPathComponent("espeak-ng-data"))
        }
    }
}

/// Real Kokoro. These run only when KOKORO_DIR holds model.onnx, voices.bin,
/// tokens.txt and espeak-ng-data/, the layout `scripts/fetch-kokoro.sh <dir>` makes:
///
///     KOKORO_DIR=~/models/kokoro scripts/test-engines.sh
@Suite(.serialized, .enabled(if: RealKokoro.directory != nil, "set KOKORO_DIR to the Kokoro files"))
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

    @Test func callsAtTheSameTimeBothFinish() async throws {
        let voice = try RealKokoro.load()
        async let english = voice.synthesize("Hello there.", language: .english)
        async let spanish = voice.synthesize("Hola, ¿qué tal?", language: .spanish)
        let (first, second) = try await (english, spanish)
        #expect(!first.samples.isEmpty)
        #expect(!second.samples.isEmpty)
    }
}

enum RealKokoro {
    static let directory: URL? = ProcessInfo.processInfo.environment["KOKORO_DIR"]
        .map { URL(fileURLWithPath: NSString(string: $0).expandingTildeInPath) }

    static func load() throws -> SherpaKokoroVoice {
        let directory = try #require(directory)
        return try SherpaKokoroVoice(modelDirectory: directory, espeakData: directory.appendingPathComponent("espeak-ng-data"))
    }
}
