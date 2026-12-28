import Foundation
import GemmaEngine
import KokoroEngine
import Testing
import TranslatorCore

/// The whole phone flow on the Mac: a recorded phrase goes through the real
/// pipeline, Gemma translates it and Kokoro speaks the translation. It also proves
/// that LiteRT-LM and sherpa-onnx (with onnxruntime) can live in one process.
///
/// The imports aren't `@testable`, so it also proves that the engines' public API is
/// all the app needs.
///
///     GEMMA_MODEL=~/models/gemma-4-E2B-it.litertlm KOKORO_DIR=~/models/kokoro scripts/test-engines.sh
@Suite(
    .serialized,
    .timeLimit(.minutes(1)),
    .enabled(
        if: ProcessInfo.processInfo.environment["GEMMA_MODEL"] != nil
            && ProcessInfo.processInfo.environment["KOKORO_DIR"] != nil,
        "set GEMMA_MODEL and KOKORO_DIR"
    )
)
struct TranslateAndSpeakTests {
    /// This suite's own LiteRT-LM cache, about 850 MB, kept between runs so it's built
    /// once. LiteRTGemmaModelTests has its own, since the two suites run at the same
    /// time. It's under $TMPDIR when that's set: Foundation's `temporaryDirectory`
    /// ignores it.
    static let cache = (ProcessInfo.processInfo.environment["TMPDIR"].map { URL(fileURLWithPath: $0, isDirectory: true) }
        ?? FileManager.default.temporaryDirectory)
        .appendingPathComponent("litert-cache-TranslateAndSpeakTests")

    @Test func aSpokenEnglishPhraseComesOutAsSpokenSpanish() async throws {
        let environment = ProcessInfo.processInfo.environment
        var settings = LiteRTGemmaModel.Settings()
        settings.backend = .cpu
        let model = try await LiteRTGemmaModel.load(
            modelURL: URL(fileURLWithPath: NSString(string: environment["GEMMA_MODEL"]!).expandingTildeInPath),
            cacheDirectory: Self.cache,
            settings: settings
        )
        let kokoro = URL(fileURLWithPath: NSString(string: environment["KOKORO_DIR"]!).expandingTildeInPath)
        let voice = try SherpaKokoroVoice(modelDirectory: kokoro, espeakData: kokoro.appendingPathComponent("espeak-ng-data"))

        // Fixture en-05: "Can you help me find my hotel?"
        let fixture = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()  // EngineIntegrationTests
            .deletingLastPathComponent()  // Tests
            .deletingLastPathComponent()  // TranslatorEngines
            .deletingLastPathComponent()  // repo root
            .appendingPathComponent("Fixtures/wav/en-05.wav")
        let audio = try WAVDecoder.decode(Data(contentsOf: fixture))
        var configuration = TranslationPipeline.Configuration(direction: Direction(source: .english, target: .spanish))
        configuration.inputSampleRate = audio.sampleRate
        let pipeline = TranslationPipeline(model: model, voice: voice, configuration: configuration)

        await pipeline.submit(audio.samples)
        var transcript: TranscriptEntry?
        var speech: [SpeechChunk] = []
        events: for await event in pipeline.events {
            switch event {
            case .translating, .translation:
                continue
            case .transcript(let entry):
                transcript = entry
            case .speech(let chunk):
                speech.append(chunk)
            case .speechDone:
                break events
            case .noSpeech, .unintelligible, .speechSkipped, .modelError, .fatal:
                Issue.record("unexpected \(event)")
                break events
            }
        }
        await pipeline.stop()

        let entry = try #require(transcript)
        #expect(entry.source.lowercased().contains("hotel"))
        #expect(entry.target.lowercased().contains("hotel"))
        #expect(!speech.isEmpty)
        #expect(speech.allSatisfy { $0.audio.sampleRate == 24_000 && $0.audio.durationSeconds > 0.3 })
    }
}
