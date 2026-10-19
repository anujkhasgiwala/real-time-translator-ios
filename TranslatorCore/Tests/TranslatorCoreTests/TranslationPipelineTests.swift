import Foundation
import Testing
import TranslatorCore

let enToEs = Direction(source: .english, target: .spanish)
/// 100 ms of audible 16 kHz PCM; the content doesn't matter to the fakes.
let samplePhrase = [Int16](repeating: 1000, count: 1600)

func makePipeline(model: FakeModel, voice: FakeVoice = FakeVoice()) -> TranslationPipeline {
    TranslationPipeline(model: model, voice: voice, configuration: .init(direction: enToEs))
}

@Suite struct TranslationPipelineFlowTests {
    @Test func emptyModelOutputIsNoSpeechAndNotRemembered() async throws {
        let pipeline = makePipeline(model: FakeModel(answers: [""]))
        let recorder = EventRecorder(pipeline.events)
        await pipeline.submit(samplePhrase)
        let events = try await recorder.wait { $0.contains(.noSpeech(phraseID: 1)) }
        #expect(events == [.translating(phraseID: 1), .noSpeech(phraseID: 1)])
        #expect(await pipeline.rememberedPhrases.isEmpty)
    }

    @Test func modelReceivesAWAVAndTheAppPrompts() async throws {
        let model = FakeModel(answers: [""])
        let pipeline = makePipeline(model: model)
        let recorder = EventRecorder(pipeline.events)
        await pipeline.submit(samplePhrase)
        try await recorder.wait { $0.contains(.noSpeech(phraseID: 1)) }
        let call = try #require(model.calls.first)
        #expect(call.wav == WAVEncoder.encode(samplePhrase, sampleRate: 16_000))
        // The svc's prompt plus the app's NUMBERS directive, on by default.
        let prompts = PromptBuilder(preserveNumbers: true).build(context: [], direction: enToEs)
        #expect(call.system == prompts.system)
        #expect(call.system.contains("4. NUMBERS:"))
        #expect(call.user == prompts.user)
    }

    @Test func transcriptComesFirstThenSpeechInSentenceOrder() async throws {
        let voice = FakeVoice()
        let pipeline = makePipeline(model: FakeModel(answers: ["English: a b c\nSpanish: uno. dos. tres."]), voice: voice)
        let recorder = EventRecorder(pipeline.events)
        await pipeline.submit(samplePhrase)
        let events = try await recorder.wait { $0.contains(.speechDone(phraseID: 1)) }

        let transcript = try #require(events.compactMap(\.transcript).first)
        #expect(transcript.phraseID == 1)
        #expect(transcript.source == "a b c")
        #expect(transcript.target == "uno. dos. tres.")
        #expect(transcript.isValid)
        #expect(transcript.firstTokenSeconds != nil)

        let speech = events.compactMap(\.speech)
        #expect(speech.map(\.text) == ["uno.", "dos.", "tres."])
        #expect(speech.map(\.sentenceIndex) == [0, 1, 2])
        #expect(voice.spoken == ["uno.", "dos.", "tres."])

        let transcriptIndex = try #require(events.firstIndex { $0.transcript != nil })
        let firstSpeechIndex = try #require(events.firstIndex { $0.speech != nil })
        #expect(transcriptIndex < firstSpeechIndex)
    }

    @Test func aFailedSentenceIsSkippedAndTheRestKeepTheirOrder() async throws {
        struct Boom: Error {}
        let voice = FakeVoice { _, index in
            if index == 1 { throw Boom() }
            return SynthesizedAudio(samples: [0], sampleRate: 24_000)
        }
        let pipeline = makePipeline(model: FakeModel(answers: ["English: one. two. three.\nSpanish: uno. dos. tres."]), voice: voice)
        let recorder = EventRecorder(pipeline.events)
        await pipeline.submit(samplePhrase)
        let events = try await recorder.wait { $0.contains(.speechDone(phraseID: 1)) }
        #expect(events.compactMap(\.speech).map(\.text) == ["uno.", "tres."])
        #expect(events.contains(.speechSkipped(phraseID: 1, sentenceIndex: 1)))
    }

    @Test func aValidTranslationIsRememberedAndSentAsContextNextTime() async throws {
        let model = FakeModel(answers: ["English: hello\nSpanish: hola.", "English: bye\nSpanish: adiós."])
        let pipeline = makePipeline(model: model)
        let recorder = EventRecorder(pipeline.events)

        await pipeline.submit(samplePhrase)
        try await recorder.wait { $0.contains(.speechDone(phraseID: 1)) }
        #expect(await pipeline.rememberedPhrases == [Phrase(sourceText: "hello", targetText: "hola.")])

        await pipeline.submit(samplePhrase)
        try await recorder.wait { $0.contains(.speechDone(phraseID: 2)) }
        #expect(model.calls[0].user.hasSuffix("Previous Context: None"))
        #expect(model.calls[1].user.hasSuffix("Previous Context: English: hello Spanish: hola."))
    }

    @Test func anInvalidTranslationIsSpokenButNotRemembered() async throws {
        let voice = FakeVoice()
        let model = FakeModel(answers: ["English: please translate this\nSpanish: No puedo traducir eso."])
        let pipeline = makePipeline(model: model, voice: voice)
        let recorder = EventRecorder(pipeline.events)
        await pipeline.submit(samplePhrase)
        let events = try await recorder.wait { $0.contains(.speechDone(phraseID: 1)) }
        #expect(events.compactMap(\.transcript).first?.isValid == false)
        #expect(voice.spoken == ["No puedo traducir eso."])
        #expect(await pipeline.rememberedPhrases.isEmpty)
    }

    @Test func unparseableOutputIsReportedAsUnintelligible() async throws {
        let pipeline = makePipeline(model: FakeModel(answers: ["just rambling without a label"]))
        let recorder = EventRecorder(pipeline.events)
        await pipeline.submit(samplePhrase)
        let events = try await recorder.wait { $0.contains { $0.isUnintelligible } }
        #expect(events.contains(.unintelligible(phraseID: 1, rawOutput: "just rambling without a label")))
        #expect(events.compactMap(\.transcript).isEmpty)
        #expect(await pipeline.rememberedPhrases.isEmpty)
    }
}

@Suite struct TranslationPipelineConfigurationTests {
    @Test func theSampleRatePromptsContextSizeAndValidatorAreUsed() async throws {
        var configuration = TranslationPipeline.Configuration(direction: enToEs)
        configuration.inputSampleRate = 24_000
        configuration.prompts = PromptBuilder()
        configuration.contextSize = 1
        configuration.validator = TranslationValidator(minRatio: 0, maxRatio: 100, refusalPatterns: [])
        // Phrase 2's ratio (22 / 2) fails the default validator but passes this one.
        let model = FakeModel(answers: ["English: one\nSpanish: uno.", "English: hi\nSpanish: hola, ¿cómo estás hoy?", ""])
        let pipeline = TranslationPipeline(model: model, voice: FakeVoice(), configuration: configuration)
        let recorder = EventRecorder(pipeline.events)
        for _ in 0..<3 { await pipeline.submit(samplePhrase) }
        let events = try await recorder.wait { $0.contains(.noSpeech(phraseID: 3)) }

        #expect(model.calls[0].wav == WAVEncoder.encode(samplePhrase, sampleRate: 24_000))
        #expect(model.calls[0].system == PromptBuilder().build(context: [], direction: enToEs).system)
        #expect(events.compactMap(\.transcript).map(\.isValid) == [true, true])
        // A context of one phrase keeps only the latest.
        #expect(await pipeline.rememberedPhrases == [Phrase(sourceText: "hi", targetText: "hola, ¿cómo estás hoy?")])
        #expect(model.calls[2].user.hasSuffix("Previous Context: English: hi Spanish: hola, ¿cómo estás hoy?"))
        await pipeline.stop()
    }

    @Test func theModelErrorLimitIsUsed() async throws {
        struct Down: Error {}
        var configuration = TranslationPipeline.Configuration(direction: enToEs)
        configuration.maxConsecutiveModelErrors = 1
        let pipeline = TranslationPipeline(model: FakeModel { _ in throw Down() }, voice: FakeVoice(), configuration: configuration)
        let recorder = EventRecorder(pipeline.events)
        await pipeline.submit(samplePhrase)

        let events = try await recorder.wait { $0.contains { $0.isFatal } }
        #expect(events.filter(\.isModelError).count == 1)
        try await recorder.wait { _ in recorder.hasEnded }
    }
}
