import Foundation

/// What the pipeline reports, in order, to the UI and audio layers.
public enum PipelineEvent: Equatable, Sendable {
    /// Stage 1 started a phrase (UI status: "Translating").
    case translating(phraseID: Int)
    /// The translation's line is complete, while the model may still be writing the
    /// transcript: the text can show before `.transcript`. Only for a phrase that stands, and
    /// at most once; `.transcript` follows unless the model then fails.
    case translation(phraseID: Int, text: String)
    /// The model produced nothing (silence or noise). Nothing is shown or remembered.
    case noSpeech(phraseID: Int)
    /// The model answered, but not in the two-line format ("Couldn't make that out").
    case unintelligible(phraseID: Int, rawOutput: String)
    /// A transcript row is ready to show.
    case transcript(TranscriptEntry)
    /// One synthesized sentence, ready to play. Sentences arrive in order.
    case speech(SpeechChunk)
    /// Synthesis failed for one sentence, so it is skipped.
    case speechSkipped(phraseID: Int, sentenceIndex: Int)
    /// Every sentence of the phrase has been synthesized or skipped.
    case speechDone(phraseID: Int)
    /// The model threw for this phrase. `message` is the raw error description, for
    /// Diagnostics; the UI shows its own text.
    case modelError(phraseID: Int, message: String)
    /// Too many model errors in a row. The pipeline has stopped.
    case fatal(message: String)
}

public struct TranscriptEntry: Equatable, Sendable, Identifiable {
    public let phraseID: Int
    public let source: String
    public let target: String
    /// False when the translation failed validation: it's shown and spoken, but not remembered.
    public let isValid: Bool
    /// From submit to the model's first text.
    public let firstTokenSeconds: Double?
    /// From submit to the model finishing.
    public let modelSeconds: Double

    public var id: Int { phraseID }

    public init(phraseID: Int, source: String, target: String, isValid: Bool, firstTokenSeconds: Double?, modelSeconds: Double) {
        self.phraseID = phraseID
        self.source = source
        self.target = target
        self.isValid = isValid
        self.firstTokenSeconds = firstTokenSeconds
        self.modelSeconds = modelSeconds
    }
}

public struct SpeechChunk: Equatable, Sendable {
    public let phraseID: Int
    public let sentenceIndex: Int
    public let text: String
    public let audio: SynthesizedAudio
    public let synthesisSeconds: Double

    public init(phraseID: Int, sentenceIndex: Int, text: String, audio: SynthesizedAudio, synthesisSeconds: Double) {
        self.phraseID = phraseID
        self.sentenceIndex = sentenceIndex
        self.text = text
        self.audio = audio
        self.synthesisSeconds = synthesisSeconds
    }
}

/// The svc's per-phrase flow, run on the phone.
///
/// Stage 1 (model) takes one phrase at a time: prompts with context, model,
/// parse, validate, remember. Stage 2 (speech) synthesizes each translation
/// sentence by sentence, in order. Stage 1 can start the next phrase while
/// stage 2 is still working on the previous one.
///
/// Speech starts as soon as the translation's line is complete. The prompt puts that line
/// first, so the voice works on it while the model is still writing the transcript.
///
/// How the app uses it:
/// - **One pipeline per session.** A stopped pipeline stays stopped, so create a new one
///   on each Start, sharing the loaded engines. That also starts the context afresh.
/// - **One consumer.** Consume `events` from one long-lived task owned by the session,
///   never from a view's `.task`. Two consumers would split the events between them.
/// - **One submitter.** Submit phrases from one sequential task. Separate
///   `Task { await submit(...) }` calls don't keep their order. Phrase ids restart at 1
///   for each pipeline.
/// - **Phrases offered early.** `submitProvisional(_:)` starts the model on a phrase the
///   speaker may not have finished, and `commit(_:)` or `withdraw(_:)` settles it. Nothing
///   of it is shown, spoken or remembered before `commit(_:)`. `withdraw(_:)` stops its
///   model run and drops it, with no event.
/// - **Always stop.** Call `stop()` on every way out of a session. As safety nets:
///   - cancelling the consumer of `events` stops the work promptly, as `stop()` would;
///   - releasing the pipeline ends `events` once the phrase in flight finishes. That
///     phrase isn't cancelled, and its speech may be dropped. This works only if the
///     consumer captures `events` rather than the pipeline, which would keep it alive.
public actor TranslationPipeline {
    public struct Configuration: Sendable {
        public var direction: Direction
        /// The sample rate of the submitted PCM, written into each phrase's WAV. Use the
        /// same value as the `PhraseSegmenter`'s `sampleRate`: both describe the same audio.
        public var inputSampleRate = 16_000
        public var maxConsecutiveModelErrors = 3
        /// How long the model may take over one phrase before it's stopped and the
        /// phrase counts as a model error. A hung engine would otherwise hold stage 1
        /// for good. On the Mac, Gemma takes 1–3 s a phrase.
        public var modelTimeout = Duration.seconds(30)
        public var contextSize = ConversationContext.defaultMaxPhrases
        /// False for text only: nothing is synthesized, and no speech events come.
        public var speaks = true
        /// Names heard in the session (see `NameHarvester`) go to the following phrases, so
        /// they're spelled the same way and kept untranslated. Off by default.
        public var learnsNames = false
        /// The svc's prompt with the app's four options: the NUMBERS directive keeps times
        /// right (docs/phase0-mac-results.md), everyday words keep out slang like "¿Qué
        /// onda?", the earlier phrases, kept apart as reference, stay out of the answer, and
        /// the translation's line comes first, so the voice can start on it sooner.
        public var prompts = PromptBuilder(
            preserveNumbers: true, avoidsSlang: true, contextStyle: .separated, translationFirst: true
        )
        public var validator = TranslationValidator()

        public init(direction: Direction) {
            self.direction = direction
        }
    }

    /// Single-consumer stream of everything the pipeline does. It ends on `stop()`.
    ///
    /// Events produced before `stop()` can still be delivered after it returns, so the
    /// session should ignore events once it has stopped. The buffer is unbounded; a
    /// consumer that keeps reading keeps it small (speech audio is about 96 KB a second).
    public nonisolated let events: AsyncStream<PipelineEvent>

    private let eventSink: AsyncStream<PipelineEvent>.Continuation
    private let model: any TranslationModel
    private let voice: any SpeechSynthesizer
    private var configuration: Configuration
    private var context: ConversationContext
    private var heardNames = HeardNames()
    private var phraseSink: AsyncStream<PendingPhrase>.Continuation?
    private var speechSink: AsyncStream<PendingSpeech>.Continuation?
    private var stageTasks: [Task<Void, Never>] = []
    private var nextPhraseID = 1
    private var consecutiveModelErrors = 0
    private var isStopped = false
    /// The phrases not yet done with, by id: for `commit(_:)` and `withdraw(_:)`.
    private var gates: [Int: PhraseGate] = [:]
    /// The model run stage 1 is reading, which `withdraw(_:)` and `stop()` cancel.
    private var reading: (id: Int, task: Task<ModelAnswer, any Error>)?
    /// The last phrase `.translating` was emitted for.
    private var announced: Int?

    public init(model: any TranslationModel, voice: any SpeechSynthesizer, configuration: Configuration) {
        precondition(
            configuration.direction.source != configuration.direction.target,
            "source and target languages must differ"
        )
        precondition(configuration.inputSampleRate > 0, "inputSampleRate must be positive")
        precondition(configuration.maxConsecutiveModelErrors > 0, "maxConsecutiveModelErrors must be positive")
        self.model = model
        self.voice = voice
        self.configuration = configuration
        self.context = ConversationContext(maxPhrases: configuration.contextSize)
        (events, eventSink) = AsyncStream.makeStream(of: PipelineEvent.self)
        // A cancelled consumer can never read events again, so stop the work.
        eventSink.onTermination = { [weak self] termination in
            guard case .cancelled = termination else { return }
            Task { await self?.stop() }
        }
    }

    /// Released without `stop()`: end the stage loops and `events`, so nothing waits forever.
    deinit {
        phraseSink?.finish()
        speechSink?.finish()
        stageTasks.forEach { $0.cancel() }
        reading?.task.cancel()
        gates.values.forEach { $0.withdraw() }
        eventSink.finish()
    }

    /// Queues a finished phrase (mono PCM at `inputSampleRate`). Returns its id, or nil once stopped.
    @discardableResult
    public func submit(_ samples: [Int16]) -> Int? {
        enqueue(samples, gate: PhraseGate(committed: true))
    }

    /// Queues a phrase the speaker may not have finished: they've paused, but not long enough
    /// to end it. The model starts on it as on any phrase, but nothing of it is shown, spoken
    /// or remembered until `commit(_:)`. Returns its id, or nil once stopped.
    @discardableResult
    public func submitProvisional(_ samples: [Int16]) -> Int? {
        enqueue(samples, gate: PhraseGate(committed: false))
    }

    /// The phrase submitted early stands as it was.
    public func commit(_ id: Int) {
        gates[id]?.commit()
        if reading?.id == id { announce(id) }
    }

    /// The phrase submitted early wasn't over: its model run stops, and it's dropped.
    public func withdraw(_ id: Int) {
        guard let gate = gates.removeValue(forKey: id) else { return }
        gate.withdraw()
        if reading?.id == id { reading?.task.cancel() }
    }

    private func enqueue(_ samples: [Int16], gate: PhraseGate) -> Int? {
        guard !isStopped else { return nil }
        startStagesIfNeeded()
        let id = nextPhraseID
        nextPhraseID += 1
        gates[id] = gate
        phraseSink?.yield(PendingPhrase(id: id, samples: samples, submittedAt: .now, gate: gate))
        return id
    }

    /// Cancels in-flight work and ends `events`. Safe to call more than once.
    ///
    /// - **After it returns:** nothing new is produced, but events already produced
    ///   may still be delivered.
    /// - **The engines go idle a little later:** LiteRT-LM within about 30 ms, and
    ///   Kokoro once its current sentence is done.
    public func stop() {
        guard !isStopped else { return }
        isStopped = true
        phraseSink?.finish()
        speechSink?.finish()
        stageTasks.forEach { $0.cancel() }
        reading?.task.cancel()
        // Stage 1 may be waiting for a phrase submitted early to be settled.
        gates.values.forEach { $0.withdraw() }
        gates = [:]
        eventSink.finish()
    }

    /// The names the session has heard so far, newest last (for tests and Diagnostics).
    public var learnedNames: [String] {
        heardNames.names
    }

    /// What's remembered for this session's direction (for tests and Diagnostics).
    public var rememberedPhrases: [Phrase] {
        context.phrases(for: configuration.direction)
    }

    private func startStagesIfNeeded() {
        guard stageTasks.isEmpty else { return }
        let (phrases, phraseSink) = AsyncStream.makeStream(of: PendingPhrase.self)
        let (speech, speechSink) = AsyncStream.makeStream(of: PendingSpeech.self)
        self.phraseSink = phraseSink
        self.speechSink = speechSink
        stageTasks = [
            Task(priority: .userInitiated) { [weak self] in
                for await phrase in phrases { await self?.translate(phrase) }
            },
            Task(priority: .userInitiated) { [weak self] in
                for await item in speech { await self?.speak(item) }
            },
        ]
    }

    private func translate(_ phrase: PendingPhrase) async {
        defer { gates[phrase.id] = nil }
        guard !isStopped, phrase.gate.decision != .withdrawn else { return }
        if phrase.gate.decision == .committed { announce(phrase.id) }

        let id = phrase.id
        let gate = phrase.gate
        let direction = configuration.direction
        let prompts = configuration.prompts.build(context: context.phrases(for: direction), direction: direction)
        let wav = WAVEncoder.encode(phrase.samples, sampleRate: configuration.inputSampleRate)

        let stream = model.translate(audioWAV: wav, systemPrompt: prompts.system, userPrompt: prompts.user)
        let speechSink = configuration.speaks ? speechSink : nil
        let eventSink = eventSink
        let (submittedAt, timeout) = (phrase.submittedAt, configuration.modelTimeout)
        let task = Task {
            try await Self.read(stream, submittedAt: submittedAt, timeout: timeout, direction: direction) { translation in
                // Its line is complete: the voice starts on it while the model writes the
                // transcript, once the phrase stands.
                gate.whenCommitted {
                    eventSink.yield(.translation(phraseID: id, text: translation))
                    speechSink?.yield(PendingSpeech(phraseID: id, text: translation))
                }
            }
        }
        reading = (id, task)
        let result = await task.result
        reading = nil
        // A phrase submitted early shows nothing until it stands. A withdrawn one, and its
        // cancelled model run, end here without an event.
        guard !isStopped, !Task.isCancelled, await gate.decided() else { return }
        announce(id)

        let answer: ModelAnswer
        switch result {
        case .success(let value):
            answer = value
        case .failure(let error):
            recordModelError(error, phraseID: id)
            return
        }
        let raw = answer.text
        let firstTokenSeconds = answer.firstTokenSeconds
        consecutiveModelErrors = 0
        let modelSeconds = phrase.submittedAt.duration(to: .now).seconds

        // No content (noise, silence) is a valid no-speech outcome, not an error.
        guard !raw.trimmed.isEmpty else {
            emit(.noSpeech(phraseID: id))
            return
        }
        guard let parsed = try? TranslationParser.parse(raw, direction: direction) else {
            emit(.unintelligible(phraseID: id, rawOutput: raw))
            return
        }

        let isValid = configuration.validator.isValid(source: parsed.source, target: parsed.target)
        emit(.transcript(TranscriptEntry(
            phraseID: id,
            source: parsed.source,
            target: parsed.target,
            isValid: isValid,
            firstTokenSeconds: firstTokenSeconds,
            modelSeconds: modelSeconds
        )))
        // Remember before speaking, so the next phrase already has this one as context.
        if isValid {
            context.append(Phrase(sourceText: parsed.source, targetText: parsed.target), for: direction)
            if configuration.learnsNames, heardNames.add(NameHarvester.names(source: parsed.source, target: parsed.target)) {
                configuration.prompts = configuration.prompts.withNames(heardNames.names)
            }
        }
        // Unless it was spoken as soon as its line was complete: the model wrote the
        // transcript first, or the translation is the last line.
        if !answer.spokeEarly, configuration.speaks {
            speechSink?.yield(PendingSpeech(phraseID: id, text: parsed.target))
        }
    }

    /// Emits `.translating` for a phrase, once: when stage 1 starts it if it stands, or when it
    /// comes to stand.
    private func announce(_ id: Int) {
        guard announced != id else { return }
        announced = id
        emit(.translating(phraseID: id))
    }

    /// Reads the model's whole answer, or throws `ModelTimeout` once `timeout` has
    /// passed. Either way the stream is done with when this returns, and a stream
    /// that's ended early stops the model. `onTranslation` gets the translation as soon as
    /// its line is complete, once.
    private static func read(
        _ stream: AsyncThrowingStream<String, Error>,
        submittedAt: ContinuousClock.Instant,
        timeout: Duration,
        direction: Direction,
        onTranslation: @escaping @Sendable (String) -> Void
    ) async throws -> ModelAnswer {
        try await withThrowingTaskGroup(of: ModelAnswer?.self) { group in
            group.addTask {
                var answer = ModelAnswer()
                for try await delta in stream {
                    if answer.firstTokenSeconds == nil {
                        answer.firstTokenSeconds = submittedAt.duration(to: .now).seconds
                    }
                    answer.text += delta
                    if !answer.spokeEarly,
                       let translation = TranslationParser.completedTranslation(in: answer.text, direction: direction) {
                        answer.spokeEarly = true
                        onTranslation(translation)
                    }
                }
                return answer
            }
            group.addTask {
                try await Task.sleep(for: timeout)
                return nil  // the timer won
            }
            defer { group.cancelAll() }
            guard let first = try await group.next(), let answer = first else {
                throw ModelTimeout(timeout: timeout)
            }
            return answer
        }
    }

    private func recordModelError(_ error: any Error, phraseID: Int) {
        consecutiveModelErrors += 1
        emit(.modelError(phraseID: phraseID, message: String(describing: error)))
        if consecutiveModelErrors >= configuration.maxConsecutiveModelErrors {
            emit(.fatal(message: "Translation failed \(consecutiveModelErrors) times in a row."))
            stop()
        }
    }

    private func speak(_ item: PendingSpeech) async {
        for (index, sentence) in SentenceSplitter.speechPieces(item.text).enumerated() {
            guard !isStopped, !Task.isCancelled else { return }
            let start = ContinuousClock.now
            do {
                let audio = try await voice.synthesize(sentence, language: configuration.direction.target)
                guard !isStopped, !Task.isCancelled else { return }
                emit(.speech(SpeechChunk(
                    phraseID: item.phraseID,
                    sentenceIndex: index,
                    text: sentence,
                    audio: audio,
                    synthesisSeconds: start.duration(to: .now).seconds
                )))
            } catch {
                guard !isStopped, !Task.isCancelled else { return }
                emit(.speechSkipped(phraseID: item.phraseID, sentenceIndex: index))
            }
        }
        guard !isStopped else { return }
        emit(.speechDone(phraseID: item.phraseID))
    }

    private func emit(_ event: PipelineEvent) {
        eventSink.yield(event)
    }
}

private struct PendingPhrase: Sendable {
    let id: Int
    let samples: [Int16]
    let submittedAt: ContinuousClock.Instant
    let gate: PhraseGate
}

private struct PendingSpeech: Sendable {
    let phraseID: Int
    let text: String
}

private struct ModelAnswer: Sendable {
    var text = ""
    var firstTokenSeconds: Double?
    /// The translation went to the voice as soon as its line was complete.
    var spokeEarly = false
}

/// The model ran past `Configuration.modelTimeout` on a phrase.
struct ModelTimeout: Error, CustomStringConvertible {
    let timeout: Duration
    var description: String { String(format: "timed out after %g s", timeout.seconds) }
}

extension Duration {
    var seconds: Double {
        Double(components.seconds) + Double(components.attoseconds) * 1e-18
    }
}
