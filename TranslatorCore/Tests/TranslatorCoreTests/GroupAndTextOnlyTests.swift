import Foundation
import Testing
import TranslatorCore

private let chunk = 1600  // 100 ms at 16 kHz
private func tone(_ amplitude: Int16, ms: Int) -> [[Int16]] {
    Array(repeating: Array(repeating: amplitude, count: chunk), count: ms / 100)
}

private func phrases(_ events: [PhraseSegmenter.Event]) -> [[Int16]] {
    events.compactMap { if case .phrase(let samples) = $0 { samples } else { nil } }
}

@Suite struct GroupPromptTests {
    @Test func theGroupDirectiveIsOffByDefault() {
        let system = PromptBuilder(preserveNumbers: true).build(context: [], direction: enToEs).system
        #expect(!system.contains("SEVERAL SPEAKERS"))
    }

    @Test func theGroupDirectiveFollowsTheNumbersOne() {
        let system = PromptBuilder(preserveNumbers: true, groupConversation: true).build(context: [], direction: enToEs).system
        #expect(system.contains("4. NUMBERS:"))
        #expect(system.contains("5. SEVERAL SPEAKERS:"))
        // The output format stays last, so the parser's two lines are unchanged.
        #expect(system.hasSuffix("English: <verbatim transcript of the audio>\nSpanish: <natural, idiomatic translation>"))
    }

    @Test func withoutNumbersTheGroupDirectiveIsFourth() {
        let system = PromptBuilder(groupConversation: true).build(context: [], direction: enToEs).system
        #expect(system.contains("4. SEVERAL SPEAKERS:"))
    }
}

@Suite struct SegmenterPreRollTests {
    @Test func preRollKeepsTheQuietAudioJustBeforeSpeech() {
        var segmenter = PhraseSegmenter(configuration: .init(preRollMs: 300))
        let soft: Int16 = 100  // under the threshold
        var events: [PhraseSegmenter.Event] = []
        for c in tone(soft, ms: 1000) + tone(3277, ms: 500) + tone(0, ms: 400) {
            events += segmenter.process(c)
        }
        let phrase = try! #require(phrases(events).first)
        // 300 ms of pre-roll, 500 ms of speech, 400 ms of trailing silence.
        #expect(phrase.count == 12 * chunk)
        #expect(Array(phrase.prefix(3 * chunk)) == [Int16](repeating: soft, count: 3 * chunk))
    }

    @Test func withoutPreRollNothingBeforeSpeechIsKept() {
        var segmenter = PhraseSegmenter()
        var events: [PhraseSegmenter.Event] = []
        for c in tone(100, ms: 1000) + tone(3277, ms: 500) + tone(0, ms: 400) {
            events += segmenter.process(c)
        }
        #expect(phrases(events).first?.count == 9 * chunk)
    }
}

@Suite struct SegmenterQuietCutTests {
    /// 6.5 s of speech, a dip under the threshold's hang (200 ms of quieter audio that still
    /// counts as speech), then more speech past the 8 s cap.
    private func talkWithADip() -> [[Int16]] {
        tone(3277, ms: 6500) + tone(400, ms: 200) + tone(3277, ms: 1500)
    }

    @Test func atTheCapThePhraseIsCutInTheQuietestPlace() {
        var segmenter = PhraseSegmenter(configuration: .init(silenceThreshold: 0.01, quietCutMs: 1500))
        var events: [PhraseSegmenter.Event] = []
        for c in talkWithADip() {
            events += segmenter.process(c)
        }
        let first = try! #require(phrases(events).first)
        // The cut falls inside the dip (6.5–6.7 s), not at 8 s.
        #expect(first.count > 65 * chunk && first.count < 67 * chunk)
        // What follows the cut starts the next phrase.
        #expect(segmenter.isCapturing)
        var rest: [PhraseSegmenter.Event] = []
        for c in tone(0, ms: 400) { rest += segmenter.process(c) }
        let second = try! #require(phrases(rest).first)
        #expect(first.count + second.count == 82 * chunk + 4 * chunk)
    }

    @Test func withoutQuietCutTheCapCutsWhereItFalls() {
        var segmenter = PhraseSegmenter()
        var events: [PhraseSegmenter.Event] = []
        for c in talkWithADip() {
            events += segmenter.process(c)
        }
        #expect(phrases(events).first?.count == 80 * chunk)
    }
}

@Suite struct TextOnlyAndEarlyTranslationTests {
    @Test func textOnlySynthesizesNothing() async throws {
        let voice = FakeVoice()
        var configuration = TranslationPipeline.Configuration(direction: enToEs)
        configuration.speaks = false
        let pipeline = TranslationPipeline(
            model: FakeModel(answers: ["Spanish: hola.\nEnglish: hello."]), voice: voice, configuration: configuration
        )
        let recorder = EventRecorder(pipeline.events)
        await pipeline.submit(samplePhrase)
        let events = try await recorder.wait { $0.contains { if case .transcript = $0 { true } else { false } } }
        // Give a stray speech stage a moment to show itself.
        try await Task.sleep(for: .milliseconds(100))
        await pipeline.stop()
        #expect(voice.spoken.isEmpty)
        #expect(!events.contains { if case .speech = $0 { true } else { false } })
        #expect(events.contains(.translation(phraseID: 1, text: "hola.")))
    }

    @Test func theTranslationShowsBeforeTheTranscript() async throws {
        let pipeline = makePipeline(model: FakeModel(answers: ["Spanish: hola.\nEnglish: hello."]))
        let recorder = EventRecorder(pipeline.events)
        await pipeline.submit(samplePhrase)
        let events = try await recorder.wait { $0.contains(.speechDone(phraseID: 1)) }
        let early = try #require(events.firstIndex(of: .translation(phraseID: 1, text: "hola.")))
        let transcript = try #require(events.firstIndex { if case .transcript = $0 { true } else { false } })
        #expect(early < transcript)
    }

    @Test func theBoardShowsAnEarlyTranslationUntilItsRowComes() {
        var board = TranscriptBoard()
        board.apply(.translating(phraseID: 1))
        board.apply(.translation(phraseID: 1, text: "hola."))
        #expect(board.earlyTranslations[1] == "hola.")
        board.apply(.transcript(TranscriptEntry(
            phraseID: 1, source: "hello.", target: "hola.", isValid: true, firstTokenSeconds: nil, modelSeconds: 0
        )))
        #expect(board.earlyTranslations.isEmpty)
        #expect(board.rows.count == 1)
        // Late, after its row: ignored.
        board.apply(.translation(phraseID: 1, text: "hola."))
        #expect(board.earlyTranslations.isEmpty)
    }
}

@Suite struct NamesPromptTests {
    @Test func theNamesDirectiveComesLastWithTheUsersSpellings() {
        let system = PromptBuilder(
            preserveNumbers: true, groupConversation: true, keepsNames: true, names: ["Anuj", " El Farolito ", ""]
        ).build(context: [], direction: enToEs).system
        #expect(system.contains("5. SEVERAL SPEAKERS:"))
        #expect(system.contains("6. NAMES:"))
        #expect(system.contains("spell it exactly like this: \"Anuj\", \"El Farolito\"."))
    }

    @Test func withoutAListTheDirectiveStillKeepsNames() {
        let system = PromptBuilder(preserveNumbers: true, keepsNames: true).build(context: [], direction: enToEs).system
        #expect(system.contains("5. NAMES: Keep the names"))
        #expect(!system.contains("spell it exactly"))
    }

}

@Suite struct NamesDuringASessionTests {
    @Test func withNamesTurnsTheDirectiveOnAndOffWithTheList() {
        let base = PromptBuilder(preserveNumbers: true, groupConversation: true)
        #expect(base.withNames(["Rosa"]).build(context: [], direction: enToEs).system.contains("\"Rosa\""))
        #expect(!base.withNames(["Rosa"]).withNames([" "]).build(context: [], direction: enToEs).system.contains("NAMES"))
        #expect(base.withNames(["Rosa"]).groupConversation)
    }

    @Test func namesHeardReachTheNextPhrase() async throws {
        let model = FakeModel(answers: ["Spanish: Kavya llegó.\nEnglish: Kavya arrived."])
        var configuration = TranslationPipeline.Configuration(direction: enToEs)
        configuration.learnsNames = true
        let pipeline = TranslationPipeline(model: model, voice: FakeVoice(), configuration: configuration)
        let recorder = EventRecorder(pipeline.events)
        await pipeline.submit(samplePhrase)
        try await recorder.wait { $0.contains(.speechDone(phraseID: 1)) }
        await pipeline.submit(samplePhrase)
        try await recorder.wait { $0.contains(.speechDone(phraseID: 2)) }
        #expect(!model.calls[0].system.contains("NAMES"))
        #expect(model.calls[1].system.contains("\"Kavya\""))
        #expect(await pipeline.learnedNames == ["Kavya"])
        await pipeline.stop()
    }

    @Test func withoutLearningNoNamesGoToThePrompt() async throws {
        let model = FakeModel(answers: ["Spanish: Kavya llegó.\nEnglish: Kavya arrived."])
        let pipeline = makePipeline(model: model)
        let recorder = EventRecorder(pipeline.events)
        await pipeline.submit(samplePhrase)
        try await recorder.wait { $0.contains(.speechDone(phraseID: 1)) }
        await pipeline.submit(samplePhrase)
        try await recorder.wait { $0.contains(.speechDone(phraseID: 2)) }
        #expect(!model.calls[1].system.contains("NAMES"))
        await pipeline.stop()
    }
}
