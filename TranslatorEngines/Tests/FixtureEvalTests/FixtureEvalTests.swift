import Foundation
import Testing
import TranslatorCore
@testable import FixtureEval

@Suite struct ScoringTests {
    @Test func textsThatDifferOnlyInCaseAndPunctuationMatch() {
        #expect(similarity("Can you help me find my hotel?", "can you help me, find my hotel") == 1)
    }

    @Test func similarityFallsWithEachEdit() {
        #expect(similarity("abcd", "abce") == 0.75)
        #expect(similarity("abc", "") == 0)
        #expect(similarity("", "") == 1)
    }

    @Test func normalizingKeepsTheColonInTimes() {
        #expect(normalized("The train leaves at 7:45.") == "the train leaves at 7:45")
        #expect(normalized("¿Cuánto   cuesta, $25?") == "cuánto cuesta 25")
    }

    @Test func aNumberCountsAsRightInDigitsOrInWords() {
        let time = ["7:45", "seven forty-five", "quarter to eight"]
        #expect(numbersRight(translation: "The train leaves at 7:45.", accepted: time) == true)
        #expect(numbersRight(translation: "The train leaves at seven forty five.", accepted: time) == true)
        #expect(numbersRight(translation: "It leaves at a quarter to eight", accepted: time) == true)
        #expect(numbersRight(translation: "The train leaves at seven fifteen.", accepted: time) == false)
    }

    @Test func normalizingKeepsDevanagariVowelSignsAndViramas() {
        // hi-08: "ट्रेन" has a virama and a vowel sign, "निकलती" two spacing vowel signs.
        // The danda (।) is punctuation.
        #expect(normalized("ट्रेन 7:45 बजे निकलती है।") == "ट्रेन 7:45 बजे निकलती है")
    }

    @Test func aDigitAndALetterAreSplitEitherWayRound() {
        #expect(normalized("7:45am") == "7:45 am")
        #expect(normalized("at7:45") == "at 7:45")
        #expect(normalized("बजे7:45") == "बजे 7:45")  // after a vowel sign too
        #expect(numbersRight(translation: "The train leaves at 7:45am.", accepted: ["7:45"]) == true)
    }

    @Test func numbersMatchWholeWordsOnly() {
        #expect(numbersRight(translation: "Cuesta 250 dólares.", accepted: ["25", "veinticinco"]) == false)
        #expect(numbersRight(translation: "Cuesta $25.", accepted: ["25", "veinticinco"]) == true)
    }

    /// The documented limit: punctuation inside a number splits it, grouping included.
    @Test func digitGroupingSplitsANumber() {
        #expect(normalized("25,000") == "25 000")
        #expect(numbersRight(translation: "It costs 25,000 dollars.", accepted: ["25"]) == true)
        #expect(numbersRight(translation: "Cuesta 25,00 €.", accepted: ["25"]) == true)
    }

    @Test func aPhraseWithoutANumberIsNotScored() {
        #expect(numbersRight(translation: "Mucho gusto.", accepted: []) == nil)
    }
}

@Suite struct SummaryTests {
    @Test func tabulatesEachLanguageAndListsNumbersAndProblems() {
        var kept = FixtureResult(id: "en-08", language: "English", target: "Italian", said: "The train leaves at 7:45.", status: .ok)
        kept.heard = "The train leaves at 7:45"
        kept.translation = "Il treno parte alle 7:45."
        kept.similarity = 1
        kept.numbersRight = true
        kept.firstTokenSeconds = 0.5
        kept.modelSeconds = 1
        var refused = FixtureResult(id: "en-01", language: "English", target: "Spanish", said: "Nice to meet you.", status: .invalid)
        refused.heard = "Nice to meet you"
        refused.translation = "No puedo"
        refused.similarity = 0.5
        refused.firstTokenSeconds = 0.7
        refused.modelSeconds = 2
        var garbled = FixtureResult(id: "es-01", language: "Spanish", target: "English", said: "Mucho gusto.", status: .unintelligible)
        garbled.detail = "hmm"
        var changed = kept
        changed.run = 2
        changed.translation = "Il treno parte alle sette e quindici."
        changed.numbersRight = false

        let lines = summary(of: [kept, refused, garbled, changed])
        #expect(lines[0].hasSuffix("  model"), "\(lines[0])")  // the model's time, not the phrase's
        #expect(!lines[0].contains("total"))
        let english = lines[1]
        #expect(english.hasPrefix("English"))
        for cell in ["3/3", "2/3", "0.83", "1/2", "0.50 s", "1.00 s"] {
            #expect(english.contains(cell), "missing \(cell) in \(english)")
        }
        #expect(lines[2].hasPrefix("Spanish") && lines[2].contains("0/1"))
        #expect(lines[3].hasPrefix("All") && lines[3].contains("3/4") && lines[3].contains("2/4"))
        #expect(lines.contains("Number phrases (✓ number kept, ✗ number lost or changed)"))
        #expect(lines.contains { $0.hasPrefix("  en-08  1/2 right") })
        #expect(lines.contains { $0 == "      ✓ 1× \"Il treno parte alle 7:45.\"" })
        #expect(lines.contains { $0 == "      ✗ 1× \"Il treno parte alle sette e quindici.\"" })
        let problems = lines.drop { $0 != "Needs a look" }
        #expect(problems.contains { $0.contains("en-01") })
        #expect(problems.contains { $0.contains("es-01") })
        #expect(!problems.contains { $0.contains("en-08") })
    }
}

@Suite struct ResultLineTests {
    @Test func aLineEndsWithItsLastField() {
        var silent = FixtureResult(id: "es-02", language: "Spanish", target: "Hindi", said: "¿Dónde está el baño?", status: .noSpeech)
        #expect(silent.line == "es-02  no-speech")
        silent.modelSeconds = 1.2
        #expect(silent.line.hasSuffix("no-speech        1.20 s"), "\(silent.line)")
        var garbled = FixtureResult(id: "es-01", language: "Spanish", target: "English", said: "Mucho gusto.", status: .unintelligible)
        garbled.detail = "hmm \"what\""
        #expect(garbled.line.hasSuffix("  \"hmm \\\"what\\\"\""), "\(garbled.line)")
    }

    @Test func aTranscribedLineSaysWhatWentWrongWithItsSpeech() {
        var spoken = FixtureResult(id: "en-01", language: "English", target: "Spanish", said: "Nice to meet you.", status: .ok)
        spoken.heard = "Nice to meet you"
        spoken.translation = "Mucho gusto. Encantado."
        #expect(spoken.line.hasSuffix("→ \"Mucho gusto. Encantado.\""))
        spoken.skippedSentences = 1
        spoken.detail = "speech timed out after 0.5 s"
        #expect(spoken.line.hasSuffix("→ \"Mucho gusto. Encantado.\"  (1 sentence skipped, speech timed out after 0.5 s)"), "\(spoken.line)")
    }
}

@Suite struct RunRecordTests {
    /// tools/mac-eval/tally_numbers.py reads these keys and status strings.
    @Test func theJSONKeepsWhatTheTallyScriptReads() throws {
        var kept = FixtureResult(id: "en-08", language: "English", target: "Italian", said: "The train leaves at 7:45.", status: .ok)
        kept.translation = "Il treno parte alle 7:45."
        let silent = FixtureResult(id: "en-09", language: "English", target: "Spanish", said: "It costs 25 dollars.", status: .noSpeech)
        var failed = FixtureResult(id: "es-08", language: "Spanish", target: "English", said: "El tren sale a las 7:45.", status: .modelError)
        failed.detail = "timed out after 60 s"
        let record = RunRecord(
            environment: RunEnvironment(date: "2026-10-19T14:30:00-07:00", device: "Mac14,6", os: "Version 26.6.2 (Build 25G83)"),
            model: "gemma-4-E2B-it.litertlm",
            backend: "cpu",
            activation: "automatic",
            prompt: "numbers",
            order: "text-first",
            seed: nil,
            voice: "kokoro",
            loadSeconds: 3.5,
            voiceLoadSeconds: 0.4,
            results: [kept, silent, failed]
        )
        let json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(record)) as? [String: Any])
        #expect(json["model"] as? String == "gemma-4-E2B-it.litertlm")
        #expect(json["prompt"] as? String == "numbers")
        let results = try #require(json["results"] as? [[String: Any]])
        #expect(results.map { $0["id"] as? String } == ["en-08", "en-09", "es-08"])
        #expect(results[0]["translation"] as? String == "Il treno parte alle 7:45.")
        #expect(results.map { $0["status"] as? String } == ["ok", "no-speech", "model-error"])
        #expect(json["date"] as? String == "2026-10-19T14:30:00-07:00")
        #expect(json["device"] as? String == "Mac14,6")
        #expect(json["os"] as? String == "Version 26.6.2 (Build 25G83)")
        // The model's load and the voice's start-up, apart.
        #expect(json["loadSeconds"] as? Double == 3.5)
        #expect(json["voiceLoadSeconds"] as? Double == 0.4)
    }

    @Test func theEnvironmentSaysWhenAndOnWhatItRan() throws {
        let environment = RunEnvironment.current()
        #expect(ISO8601DateFormatter().date(from: environment.date) != nil, "\(environment.date)")
        #if os(macOS)
        #expect(environment.device.contains("Mac"), "\(environment.device)")  // e.g. Mac14,6, not arm64
        #endif
        #expect(environment.os.contains("Version"), "\(environment.os)")
    }
}

@Suite struct SpeechSummaryTests {
    @Test func speechColumnsAppearOnlyWhenAVoiceRan() {
        var spoken = FixtureResult(id: "en-01", language: "English", target: "Spanish", said: "Nice to meet you.", status: .ok)
        spoken.heard = "Nice to meet you"
        spoken.translation = "Mucho gusto."
        spoken.firstTokenSeconds = 0.5
        spoken.modelSeconds = 1
        spoken.firstAudioSeconds = 1.8
        spoken.synthesisSeconds = [0.4, 0.5]
        spoken.audioSeconds = 2
        let withSpeech = summary(of: [spoken])
        #expect(withSpeech[0].contains("first audio") && withSpeech[0].contains("speech RTF"))
        #expect(withSpeech[1].contains("1.80 s") && withSpeech[1].contains("0.45"))

        spoken.firstAudioSeconds = nil
        spoken.synthesisSeconds = nil
        spoken.audioSeconds = nil
        #expect(!summary(of: [spoken])[0].contains("first audio"))
    }

    @Test func aVoiceThatFailedEverySentenceStillShowsAndNeedsALook() {
        var unspoken = FixtureResult(id: "en-01", language: "English", target: "Spanish", said: "Nice to meet you.", status: .ok)
        unspoken.heard = "Nice to meet you"
        unspoken.translation = "Mucho gusto. Encantado."
        unspoken.modelSeconds = 1
        unspoken.skippedSentences = 2
        let lines = summary(of: [unspoken])
        #expect(lines[0].contains("first audio") && lines[0].contains("speech RTF"), "\(lines[0])")
        let problems = lines.drop { $0 != "Needs a look" }
        #expect(problems.contains { $0.contains("en-01") && $0.hasSuffix("  (2 sentences skipped)") }, "\(lines)")
    }

    @Test func aSpeechTimeoutNeedsALook() {
        var timedOut = FixtureResult(id: "en-08", language: "English", target: "Italian", said: "The train leaves at 7:45.", status: .ok)
        timedOut.heard = "The train leaves at 7:45"
        timedOut.translation = "Il treno parte. Alle 7:45."
        timedOut.modelSeconds = 1
        timedOut.firstAudioSeconds = 1.5
        timedOut.synthesisSeconds = [0.4]
        timedOut.audioSeconds = 1
        timedOut.detail = "speech timed out after 60 s"
        let problems = summary(of: [timedOut]).drop { $0 != "Needs a look" }
        #expect(problems.contains { $0.hasSuffix("→ \"Il treno parte. Alle 7:45.\"  (speech timed out after 60 s)") }, "\(problems)")
    }
}

/// The time limit makes a timer that never fires fail a test instead of hanging the run.
@Suite(.timeLimit(.minutes(1))) struct EvaluationTests {
    /// The repo's Fixtures, found from this file's location.
    static let fixtures = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()  // FixtureEvalTests
        .deletingLastPathComponent()  // Tests
        .deletingLastPathComponent()  // TranslatorEngines
        .deletingLastPathComponent()  // repo root
        .appendingPathComponent("Fixtures")

    func fixture(_ id: String) throws -> Fixture {
        try #require(Fixture.all(in: Self.fixtures).first { $0.id == id })
    }

    @Test func everyFixtureLoadsAndHasItsRecording() throws {
        let all = try Fixture.all(in: Self.fixtures)
        #expect(all.count == 50)
        #expect(all.filter { $0.numbers != nil }.count == 10)
        for fixture in all {
            #expect(try fixture.audio(in: Self.fixtures).sampleRate == 16_000)
        }
    }

    @Test func aValidAnswerIsScored() async throws {
        let model = CannedModel("English: The train leaves at 7:45\nItalian: Il treno parte alle 7:45.")
        let result = try await evaluate(try fixture("en-08"), in: Self.fixtures, model: model, voice: Mute(), preserveNumbers: true)
        #expect(result.status == .ok)
        #expect(result.heard == "The train leaves at 7:45")
        #expect(result.translation == "Il treno parte alle 7:45.")
        #expect(result.similarity == 1)
        #expect(result.numbersRight == true)
        #expect(result.firstTokenSeconds != nil)
        #expect(result.modelSeconds != nil)
        #expect(model.systemPrompts.first?.contains("4. NUMBERS:") == true)
    }

    @Test func theSvcPromptLeavesTheNumbersDirectiveOut() async throws {
        let model = CannedModel("English: Nice to meet you\nSpanish: Mucho gusto.")
        _ = try await evaluate(try fixture("en-01"), in: Self.fixtures, model: model, voice: Mute(), preserveNumbers: false)
        #expect(model.systemPrompts.first?.contains("NUMBERS") == false)
    }

    @Test func aChangedNumberIsCaught() async throws {
        let model = CannedModel("English: The train leaves at 7:45\nItalian: Il treno parte alle sette e quindici.")
        let result = try await evaluate(try fixture("en-08"), in: Self.fixtures, model: model, voice: Mute(), preserveNumbers: true)
        #expect(result.status == .ok)
        #expect(result.numbersRight == false)
    }

    @Test func speechIsTimedWhenWaitingForIt() async throws {
        let model = CannedModel("English: The train leaves at 7:45\nItalian: Il treno parte. Alle 7:45.")
        let result = try await evaluate(
            try fixture("en-08"), in: Self.fixtures, model: model, voice: OneSecondVoice(), preserveNumbers: true, waitForSpeech: true
        )
        #expect(result.status == .ok)
        #expect(result.synthesisSeconds?.count == 2)  // two sentences
        #expect(result.audioSeconds == 2)
        #expect(result.skippedSentences == nil)
        let firstAudio = try #require(result.firstAudioSeconds)
        #expect(firstAudio >= (result.modelSeconds ?? 0))
    }

    @Test func aSentenceTheVoiceFailsOnIsCounted() async throws {
        let model = CannedModel("English: Nice to meet you\nSpanish: Mucho gusto. Encantado.")
        let result = try await evaluate(
            try fixture("en-01"), in: Self.fixtures, model: model, voice: OneSecondVoice(failing: "Encantado."), preserveNumbers: true, waitForSpeech: true
        )
        #expect(result.synthesisSeconds?.count == 1)
        #expect(result.skippedSentences == 1)
    }

    @Test func withoutWaitingNoSpeechIsRecorded() async throws {
        let model = CannedModel("English: Nice to meet you\nSpanish: Mucho gusto.")
        let result = try await evaluate(try fixture("en-01"), in: Self.fixtures, model: model, voice: OneSecondVoice(), preserveNumbers: true)
        #expect(result.firstAudioSeconds == nil)
        #expect(result.synthesisSeconds == nil)
    }

    @Test func everyOutcomeIsRecordedAndTimed() async throws {
        let en01 = try fixture("en-01")
        func run(_ model: any TranslationModel) async throws -> FixtureResult {
            try await evaluate(en01, in: Self.fixtures, model: model, voice: Mute(), preserveNumbers: true)
        }
        let silence = try await run(CannedModel(""))
        #expect(silence.status == .noSpeech)
        let garbled = try await run(CannedModel("just noise"))
        #expect(garbled.status == .unintelligible)
        #expect(garbled.detail == "just noise")
        let refused = try await run(CannedModel("English: Nice to meet you\nSpanish: No puedo traducir eso."))
        #expect(refused.status == .invalid)
        #expect(refused.translation == "No puedo traducir eso.")
        let failed = try await run(FailingModel())
        #expect(failed.status == .modelError)
        #expect(failed.detail == "model down")
        // Failures are timed too, so a slow one still shows in the medians.
        for result in [silence, garbled, refused, failed] {
            #expect(result.modelSeconds != nil, "no time for \(result.status)")
        }
    }

    @Test func cancellingStopsThePipelineAndThrows() async throws {
        let model = StalledModel()
        let en01 = try fixture("en-01")
        let evaluation = Task {
            try await evaluate(en01, in: Self.fixtures, model: model, voice: Mute(), preserveNumbers: true)
        }
        try await waitUntil { model.callCount == 1 }
        evaluation.cancel()
        await #expect(throws: CancellationError.self) { try await evaluation.value }
        // Stopping the pipeline cancels the model's stream.
        try await waitUntil { model.endings == ["cancelled"] }
    }

    @Test func aFixtureThatRunsOutOfTimeIsAModelError() async throws {
        let model = StalledModel()
        let result = try await evaluate(
            try fixture("en-08"), in: Self.fixtures, model: model, voice: Mute(), preserveNumbers: true, timeout: .milliseconds(200)
        )
        #expect(result.status == .modelError)
        #expect(result.detail == "timed out after 0.2 s")
        let seconds = try #require(result.modelSeconds)
        #expect(seconds >= 0.2)  // no upper bound: the suite's start-up can delay the timer
        #expect(result.numbersRight == false)  // a number phrase that never came back lost its number
        try await waitUntil { model.endings == ["cancelled"] }
    }

    @Test func aVoiceThatHangsKeepsTheTranscriptAndBlamesTheSpeech() async throws {
        // The model answers at once. The voice speaks the first sentence, then hangs on
        // the second, deaf to cancellation, as Kokoro would.
        let model = CannedModel("English: The train leaves at 7:45\nItalian: Il treno parte. Alle 7:45.")
        // The timeout leaves room for the suite's start-up, when other tests can hold every
        // thread for a couple of seconds and delay the transcript.
        let gate = Gate()
        let result = try await evaluate(
            try fixture("en-08"), in: Self.fixtures, model: model, voice: OneSecondVoice(held: ("Alle 7:45.", gate)),
            preserveNumbers: true, waitForSpeech: true, timeout: .seconds(4)
        )
        await gate.open()  // so the voice's call doesn't outlive the test
        #expect(result.status == .ok)
        #expect(result.translation == "Il treno parte. Alle 7:45.")
        #expect(result.numbersRight == true)
        #expect(result.detail == "speech timed out after 4 s")
        #expect(result.synthesisSeconds?.count == 1)  // the sentence spoken before the hang
        // The model's own time, not the timeout's: it ended before the first sentence was heard.
        let modelSeconds = try #require(result.modelSeconds)
        let firstAudio = try #require(result.firstAudioSeconds)
        #expect(modelSeconds <= firstAudio && modelSeconds < 4, "model \(modelSeconds) s, first audio \(firstAudio) s")
    }

    @Test func eventsThatEndEarlyGiveWhatTheReaderHad() async throws {
        let en01 = try fixture("en-01")
        let (silent, silentSink) = AsyncStream.makeStream(of: PipelineEvent.self)
        silentSink.yield(.translating(phraseID: 1))
        silentSink.finish()
        #expect(await collectOutcome(of: en01, in: silent, submitted: .now, waitForSpeech: false) == .nothing)

        // Waiting for speech, a transcript whose speech never finished comes back unspoken.
        let (unspoken, unspokenSink) = AsyncStream.makeStream(of: PipelineEvent.self)
        unspokenSink.yield(.transcript(TranscriptEntry(
            phraseID: 1, source: "Nice to meet you", target: "Mucho gusto.", isValid: true, firstTokenSeconds: 0.5, modelSeconds: 1
        )))
        unspokenSink.finish()
        let reading = await collectOutcome(of: en01, in: unspoken, submitted: .now, waitForSpeech: true)
        guard case .unspoken(let result) = reading else {
            Issue.record("expected an unspoken transcript, got \(reading)")
            return
        }
        #expect(result.status == .ok && result.translation == "Mucho gusto.")
    }

    @Test func aFixtureThePipelineCantRunThrowsInsteadOfTrapping() async throws {
        func run(_ fixture: Fixture) async throws {
            _ = try await evaluate(fixture, in: Self.fixtures, model: CannedModel(""), voice: Mute(), preserveNumbers: true)
        }
        let unknown = Fixture(id: "xx-01", language: "Klingon", voice: "Samantha", target: "English", text: "nuqneH", numbers: nil)
        await #expect(throws: FixtureEvalError.unknownLanguage(fixture: "xx-01", language: "Klingon")) { try await run(unknown) }
        let same = Fixture(id: "en-01", language: "English", voice: "Samantha", target: "English", text: "Nice to meet you.", numbers: nil)
        await #expect(throws: FixtureEvalError.sameLanguage(fixture: "en-01", language: "English")) { try await run(same) }
        let unrecorded = Fixture(id: "en-99", language: "English", voice: "Samantha", target: "Spanish", text: "Hello.", numbers: nil)
        let error = await #expect(throws: FixtureEvalError.self) { try await run(unrecorded) }
        if case .unreadableRecording(fixture: "en-99", let reason)? = error {
            #expect(reason.contains("en-99.wav"), "\(reason)")
        } else {
            Issue.record("expected unreadableRecording, got \(String(describing: error))")
        }
    }

    @Test func validationFindsWhatEvaluateWouldThrowOn() throws {
        try fixture("en-01").validate(in: Self.fixtures)
        let same = Fixture(id: "en-01", language: "English", voice: "Samantha", target: "English", text: "Nice to meet you.", numbers: nil)
        #expect(throws: FixtureEvalError.sameLanguage(fixture: "en-01", language: "English")) { try same.validate(in: Self.fixtures) }
        let unrecorded = Fixture(id: "en-99", language: "English", voice: "Samantha", target: "Spanish", text: "Hello.", numbers: nil)
        #expect(throws: FixtureEvalError.self) { try unrecorded.validate(in: Self.fixtures) }
        #expect("\(FixtureEvalError.unknownLanguage(fixture: "xx-01", language: "Klingon"))" == "xx-01: unknown language \"Klingon\"")
    }

    /// The app shows `localizedDescription`, which would otherwise be a generic line.
    @Test func errorsReadTheSameInTheApp() {
        let errors: [FixtureEvalError] = [
            .unknownLanguage(fixture: "xx-01", language: "Klingon"),
            .sameLanguage(fixture: "en-01", language: "English"),
            .unreadableRecording(fixture: "en-99", reason: "no such file"),
            .noOutcome(fixture: "en-02"),
        ]
        for error in errors {
            #expect(error.localizedDescription == error.description)
        }
    }
}

/// Polls `condition` every 5 ms until it holds, and fails the test if it doesn't within
/// `timeout`, which is generous because the suite's start-up can delay everything.
private func waitUntil(timeout: Duration = .seconds(10), _ condition: () -> Bool) async throws {
    let deadline = ContinuousClock.now + timeout
    while !condition() {
        try #require(ContinuousClock.now < deadline, "condition still false after \(timeout)")
        try await Task.sleep(for: .milliseconds(5))
    }
}

/// Answers every phrase with the same text and records the system prompts it got.
private final class CannedModel: TranslationModel, @unchecked Sendable {
    private let answer: String
    private let lock = NSLock()
    private var prompts: [String] = []

    init(_ answer: String) {
        self.answer = answer
    }

    var systemPrompts: [String] { lock.withLock { prompts } }

    func translate(audioWAV: Data, systemPrompt: String, userPrompt: String) -> AsyncThrowingStream<String, Error> {
        lock.withLock { prompts.append(systemPrompt) }
        let answer = self.answer
        return AsyncThrowingStream { continuation in
            if !answer.isEmpty {
                continuation.yield(answer)
            }
            continuation.finish()
        }
    }
}

/// Throws for every phrase.
private struct FailingModel: TranslationModel {
    struct Down: Error, CustomStringConvertible {
        var description: String { "model down" }
    }

    func translate(audioWAV: Data, systemPrompt: String, userPrompt: String) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { $0.finish(throwing: Down()) }
    }
}

/// Never answers. Records how many phrases it got and how each stream ended.
private final class StalledModel: TranslationModel, @unchecked Sendable {
    private let lock = NSLock()
    private var calls = 0
    private var recordedEndings: [String] = []
    private var openStreams: [AsyncThrowingStream<String, Error>.Continuation] = []

    var callCount: Int { lock.withLock { calls } }
    /// How each stream ended: "cancelled" or "finished".
    var endings: [String] { lock.withLock { recordedEndings } }

    func translate(audioWAV: Data, systemPrompt: String, userPrompt: String) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            continuation.onTermination = { [weak self] reason in
                let name = if case .cancelled = reason { "cancelled" } else { "finished" }
                self?.lock.withLock { self?.recordedEndings.append(name) }
            }
            // Kept and never finished, so the stream stays open until its reader goes away.
            lock.withLock {
                calls += 1
                openStreams.append(continuation)
            }
        }
    }
}

/// One second of silence per sentence, except for the sentence it fails on and the one
/// it's held on.
private struct OneSecondVoice: SpeechSynthesizer {
    struct Failure: Error {}
    var failing: String?
    /// Waits at the gate, deaf to cancellation, as Kokoro would be.
    var held: (sentence: String, gate: Gate)?

    func synthesize(_ text: String, language: Language) async throws -> SynthesizedAudio {
        if text == failing { throw Failure() }
        if let held, text == held.sentence { await held.gate.wait() }
        return SynthesizedAudio(samples: [Float](repeating: 0, count: 24_000), sampleRate: 24_000)
    }
}

/// A latch that holds a fake in the middle of a call.
private actor Gate {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        guard !isOpen else { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func open() {
        isOpen = true
        waiters.forEach { $0.resume() }
        waiters.removeAll()
    }
}

private struct Mute: SpeechSynthesizer {
    func synthesize(_ text: String, language: Language) async throws -> SynthesizedAudio {
        SynthesizedAudio(samples: [], sampleRate: 24_000)
    }
}
