import Foundation
import Testing
import TranslatorCore

@Suite struct TranslationPipelineConcurrencyTests {
    @Test func theNextPhraseIsTranslatedWhileSpeechIsBusy() async throws {
        let gate = Gate()
        let voice = FakeVoice { _, _ in
            await gate.wait()
            return SynthesizedAudio(samples: [0], sampleRate: 24_000)
        }
        let model = FakeModel(answers: ["English: one\nSpanish: uno.", "English: two\nSpanish: dos."])
        let pipeline = makePipeline(model: model, voice: voice)
        let recorder = EventRecorder(pipeline.events)

        await pipeline.submit(samplePhrase)
        await pipeline.submit(samplePhrase)
        // Phrase 2's transcript arrives while phrase 1's speech is still held at the gate.
        let events = try await recorder.wait { $0.contains { $0.transcript?.phraseID == 2 } }
        #expect(!events.contains(.speechDone(phraseID: 1)))

        await gate.open()
        let done = try await recorder.wait { $0.contains(.speechDone(phraseID: 2)) }
        #expect(done.compactMap(\.speech).map(\.text) == ["uno.", "dos."])
    }

    @Test func phrasesAreTranslatedOneAtATimeInOrder() async throws {
        let gate = Gate()
        let model = FakeModel { index in
            if index == 0 { await gate.wait() }
            return index == 0 ? "English: one\nSpanish: uno." : "English: two\nSpanish: dos."
        }
        let pipeline = makePipeline(model: model)
        let recorder = EventRecorder(pipeline.events)

        await pipeline.submit(samplePhrase)
        await pipeline.submit(samplePhrase)
        try await recorder.wait { $0.contains(.translating(phraseID: 1)) }
        try await Task.sleep(for: .milliseconds(50))
        #expect(model.calls.count == 1)

        await gate.open()
        let events = try await recorder.wait { $0.contains(.speechDone(phraseID: 2)) }
        #expect(events.compactMap(\.transcript).map(\.phraseID) == [1, 2])
    }

    @Test func threeModelErrorsInARowStopThePipeline() async throws {
        struct Down: Error {}
        let pipeline = makePipeline(model: FakeModel { _ in throw Down() })
        let recorder = EventRecorder(pipeline.events)
        for _ in 0..<3 { await pipeline.submit(samplePhrase) }

        let events = try await recorder.wait { $0.contains { $0.isFatal } }
        #expect(events.filter(\.isModelError).count == 3)
        #expect(await pipeline.submit(samplePhrase) == nil)
        try await recorder.wait { _ in recorder.hasEnded }
    }

    @Test func aSuccessResetsTheErrorCount() async throws {
        struct Down: Error {}
        // Calls 0, 1, 3 and 4 fail; call 2 succeeds (no speech). That's never 3 in a row.
        let model = FakeModel { index in
            if index == 2 { return "" }
            throw Down()
        }
        let pipeline = makePipeline(model: model)
        let recorder = EventRecorder(pipeline.events)
        for _ in 0..<5 { await pipeline.submit(samplePhrase) }

        try await recorder.wait { events in
            events.filter { $0.isModelError || $0 == .noSpeech(phraseID: 3) }.count == 5
        }
        await pipeline.stop()
        try await recorder.wait { _ in recorder.hasEnded }
        #expect(!recorder.events.contains { $0.isFatal })
    }

    @Test func stopCancelsInFlightWorkAndEndsEvents() async throws {
        let gate = Gate()
        let model = FakeModel { _ in
            await gate.wait()
            return "English: hi\nSpanish: hola."
        }
        let pipeline = makePipeline(model: model)
        let recorder = EventRecorder(pipeline.events)

        await pipeline.submit(samplePhrase)
        try await recorder.wait { $0.contains(.translating(phraseID: 1)) }
        await pipeline.stop()
        // stop() reached the model's stream while the model was still held at the gate.
        #expect(model.terminations == ["cancelled"])
        await gate.open()
        try await recorder.wait { _ in recorder.hasEnded }
        try await Task.sleep(for: .milliseconds(50))

        #expect(recorder.events == [.translating(phraseID: 1)])
        #expect(await pipeline.submit(samplePhrase) == nil)
    }

    @Test func theNextPhraseSeesThePreviousOneAsContextWhileItIsStillSpoken() async throws {
        let gate = Gate()
        let voice = FakeVoice { _, _ in
            await gate.wait()
            return SynthesizedAudio(samples: [0], sampleRate: 24_000)
        }
        let model = FakeModel(answers: ["English: one\nSpanish: uno.", "English: two\nSpanish: dos."])
        let pipeline = makePipeline(model: model, voice: voice)
        let recorder = EventRecorder(pipeline.events)

        await pipeline.submit(samplePhrase)
        await pipeline.submit(samplePhrase)
        // Phrase 1 is still held in speech when phrase 2 is translated, yet it's already context.
        try await recorder.wait { $0.contains { $0.transcript?.phraseID == 2 } }
        #expect(model.calls[1].user.hasSuffix("Previous Context: English: one Spanish: uno."))

        await gate.open()
        await pipeline.stop()
    }

    @Test func cancellingTheEventConsumerStopsThePipeline() async throws {
        let gate = Gate()
        let model = FakeModel { _ in
            await gate.wait()
            return ""
        }
        let pipeline = makePipeline(model: model)
        let consumer = Task { for await _ in pipeline.events {} }
        await pipeline.submit(samplePhrase)
        let deadline = ContinuousClock.now + .seconds(2)
        while model.calls.isEmpty, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }

        consumer.cancel()
        await consumer.value
        // The stop runs in a task of its own. It cancels the model's stream, which is
        // still held at the gate, so the GPU work stops too.
        while model.terminations.isEmpty, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(model.terminations == ["cancelled"])
        #expect(await pipeline.submit(samplePhrase) == nil)
        await gate.open()
    }

    @Test func releasingThePipelineEndsEvents() async throws {
        var pipeline: TranslationPipeline? = makePipeline(model: FakeModel(answers: [""]))
        let recorder = EventRecorder(pipeline!.events)
        await pipeline!.submit(samplePhrase)
        try await recorder.wait { $0.contains(.noSpeech(phraseID: 1)) }
        pipeline = nil
        try await recorder.wait { _ in recorder.hasEnded }
    }

    @Test func stopDuringSpeechDropsTheRemainingSentences() async throws {
        let gate = Gate()
        let voice = FakeVoice { _, _ in
            await gate.wait()
            return SynthesizedAudio(samples: [0], sampleRate: 24_000)
        }
        let pipeline = makePipeline(model: FakeModel(answers: ["English: a. b.\nSpanish: uno. dos."]), voice: voice)
        let recorder = EventRecorder(pipeline.events)

        await pipeline.submit(samplePhrase)
        // Wait until stage 2 is inside the first synthesis call, held at the gate.
        try await recorder.wait { _ in voice.spoken == ["uno."] }
        await pipeline.stop()
        await gate.open()
        try await recorder.wait { _ in recorder.hasEnded }
        try await Task.sleep(for: .milliseconds(50))

        #expect(recorder.events.compactMap(\.speech).isEmpty)
        #expect(voice.spoken == ["uno."])
    }
}
