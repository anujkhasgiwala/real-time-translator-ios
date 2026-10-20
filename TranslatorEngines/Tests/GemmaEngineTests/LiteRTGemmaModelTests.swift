import Foundation
import Testing
import TranslatorCore
@testable import GemmaEngine

/// These load the real model, so they run only when GEMMA_MODEL points at a
/// `.litertlm` file:
///
///     GEMMA_MODEL=~/models/gemma-4-E2B-it.litertlm scripts/test-engines.sh
///
/// The time limit makes a stalled engine fail a test instead of hanging the run.
@Suite(
    .serialized,
    .timeLimit(.minutes(1)),
    .enabled(if: RealModel.url != nil, "set GEMMA_MODEL to a .litertlm file")
)
struct LiteRTGemmaModelTests {
    /// About 30 s of output on a Mac CPU, unless something stops it.
    static let longAnswer = "Repeat the word hello 400 times, separated by spaces. Never stop early."

    @Test func transcribesAndTranslatesASpokenPhrase() async throws {
        let model = try await RealModel.load()
        let parsed = try await RealModel.translateHotelPhrase(model)
        #expect(parsed.source.lowercased().contains("hotel"))
        #expect(parsed.target.lowercased().contains("hotel"))
    }

    @Test func cancellingStopsLiteRTPromptlyAndTheModelStaysUsable() async throws {
        let model = try await RealModel.load(maxOutputTokens: 1024)
        let (firstText, firstTextSink) = AsyncStream.makeStream(of: Void.self)
        let generation = Task {
            defer { firstTextSink.finish() }  // so a phrase that ends without text fails fast
            try await model.generate(
                audioWAV: try RealModel.fixture("en-05"),
                systemPrompt: Self.longAnswer,
                userPrompt: "Begin."
            ) { _ in firstTextSink.yield() }
        }
        for await _ in firstText { break }

        let cancelledAt = ContinuousClock.now
        generation.cancel()
        // generate() returns only once LiteRT-LM has actually stopped.
        await #expect(throws: CancellationError.self) { try await generation.value }
        #expect(cancelledAt.duration(to: .now) < .seconds(2))

        let parsed = try await RealModel.translateHotelPhrase(model)
        #expect(parsed.source.lowercased().contains("hotel"))
    }

    @Test func aCancelBeforeOrDuringPrefillStillStopsLiteRT() async throws {
        let model = try await RealModel.load(maxOutputTokens: 1024)
        let wav = try RealModel.fixture("en-05")
        // Cancelled before generate() starts, so the cancel races the message being queued.
        let earlyStart = ContinuousClock.now
        let early = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            try await model.generate(audioWAV: wav, systemPrompt: Self.longAnswer, userPrompt: "Begin.") { _ in }
        }
        await #expect(throws: CancellationError.self) { try await early.value }
        // A lost cancel would generate all 1024 tokens before failing, about 30 s.
        #expect(earlyStart.duration(to: .now) < .seconds(2))
        // Cancelled during prefill.
        for delay in [100, 300] {
            let generation = Task {
                try await model.generate(audioWAV: wav, systemPrompt: Self.longAnswer, userPrompt: "Begin.") { _ in }
            }
            try await Task.sleep(for: .milliseconds(delay))
            let cancelledAt = ContinuousClock.now
            generation.cancel()
            await #expect(throws: CancellationError.self) { try await generation.value }
            #expect(cancelledAt.duration(to: .now) < .seconds(2), "cancelled after \(delay) ms")
        }
        // The engine is still usable after all those cancels.
        let parsed = try await RealModel.translateHotelPhrase(model)
        #expect(parsed.source.lowercased().contains("hotel"))
    }

    @Test func droppingTheStreamStopsLiteRT() async throws {
        let model = try await RealModel.load(maxOutputTokens: 1024)
        let wav = try RealModel.fixture("en-05")
        func readOnePiece() async throws {
            for try await _ in model.translate(audioWAV: wav, systemPrompt: Self.longAnswer, userPrompt: "Begin.") {
                break
            }
        }
        try await readOnePiece()

        // Had the long answer gone on, this phrase would wait behind it.
        let start = ContinuousClock.now
        _ = try await RealModel.translateHotelPhrase(model)
        #expect(start.duration(to: .now) < .seconds(10))
    }
}

enum RealModel {
    static let url: URL? = ProcessInfo.processInfo.environment["GEMMA_MODEL"]
        .map { URL(fileURLWithPath: NSString(string: $0).expandingTildeInPath) }

    /// This suite's own LiteRT-LM cache, about 850 MB, kept between runs so it's built
    /// once. TranslateAndSpeakTests has its own, since the two suites run at the same
    /// time. It's under $TMPDIR when that's set: Foundation's `temporaryDirectory`
    /// ignores it.
    static let cache = (ProcessInfo.processInfo.environment["TMPDIR"].map { URL(fileURLWithPath: $0, isDirectory: true) }
        ?? FileManager.default.temporaryDirectory)
        .appendingPathComponent("litert-cache-LiteRTGemmaModelTests")

    /// The repo's Fixtures/wav, found from this file's location.
    static let fixtures = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()  // GemmaEngineTests
        .deletingLastPathComponent()  // Tests
        .deletingLastPathComponent()  // TranslatorEngines
        .deletingLastPathComponent()  // repo root
        .appendingPathComponent("Fixtures/wav")

    static func fixture(_ id: String) throws -> Data {
        try Data(contentsOf: fixtures.appendingPathComponent("\(id).wav"))
    }

    static func load(maxOutputTokens: Int = 256) async throws -> LiteRTGemmaModel {
        var settings = LiteRTGemmaModel.Settings()
        settings.backend = .cpu
        settings.seed = 0
        settings.maxOutputTokens = maxOutputTokens
        return try await LiteRTGemmaModel.load(
            modelURL: try #require(url),
            cacheDirectory: cache,
            settings: settings
        )
    }

    /// Fixture en-05 says "Can you help me find my hotel?".
    static func translateHotelPhrase(_ model: LiteRTGemmaModel) async throws -> ParsedTranslation {
        let prompts = PromptBuilder().build(context: [], direction: Direction(source: .english, target: .spanish))
        var raw = ""
        for try await piece in model.translate(audioWAV: try fixture("en-05"), systemPrompt: prompts.system, userPrompt: prompts.user) {
            raw += piece
        }
        return try TranslationParser.parse(raw)
    }
}
