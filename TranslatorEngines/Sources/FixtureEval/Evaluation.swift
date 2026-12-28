import Foundation
import TranslatorCore

public enum FixtureEvalError: Error, Equatable {
    /// fixtures.json names a language the app doesn't have.
    case unknownLanguage(fixture: String, language: String)
    /// The fixture translates a language into itself, which the pipeline doesn't allow.
    case sameLanguage(fixture: String, language: String)
    /// The fixture's recording is missing or isn't 16-bit mono PCM.
    case unreadableRecording(fixture: String, reason: String)
    /// The pipeline's events ended before the phrase's outcome, or before its speech
    /// was done when `evaluate` was waiting for it.
    case noOutcome(fixture: String)
}

extension FixtureEvalError: CustomStringConvertible {
    public var description: String {
        switch self {
        case .unknownLanguage(let fixture, let language): "\(fixture): unknown language \"\(language)\""
        case .sameLanguage(let fixture, let language): "\(fixture): source and target are both \(language)"
        case .unreadableRecording(let fixture, let reason): "\(fixture): can't use its recording: \(reason)"
        case .noOutcome(let fixture): "\(fixture): the pipeline's events ended before the outcome"
        }
    }
}

/// The same sentence for the app, which shows `localizedDescription`.
extension FixtureEvalError: LocalizedError {
    public var errorDescription: String? { description }
}

/// Runs one fixture through a fresh `TranslationPipeline`, so no context carries
/// over, and scores what comes back. engine-eval on the Mac and the app's
/// Diagnostics screen both use this, so their numbers can be compared directly.
///
/// - **Speech:** with `waitForSpeech`, it also waits for the voice to finish the
///   translation, and records when the first sentence was ready and how long synthesis took.
/// - **Timing:** every outcome gets `modelSeconds`, measured from just before the phrase
///   is submitted. Failures too, so a slow one still counts in the medians.
/// - **Timeout:** `timeout` covers the whole fixture, from submit to the outcome, plus the
///   speech when waiting for it. If the model runs out of time, the result is a
///   `.modelError` that says so, with the time it took. If only the speech does, the
///   transcript is kept, with its status, translation and model time, and `detail` says
///   the speech timed out: a hung voice isn't the model's fault.
/// - **Errors:** it throws `FixtureEvalError` for a fixture it can't run or for events that
///   end without an outcome, and `CancellationError` when its task is cancelled, rather
///   than report an outcome it didn't see. The pipeline is stopped on every way out.
public func evaluate(
    _ fixture: Fixture,
    in fixturesDirectory: URL,
    model: any TranslationModel,
    voice: any SpeechSynthesizer,
    preserveNumbers: Bool,
    avoidsSlang: Bool = false,
    translationFirst: Bool = false,
    waitForSpeech: Bool = false,
    timeout: Duration = .seconds(60)
) async throws -> FixtureResult {
    var configuration = TranslationPipeline.Configuration(direction: try fixture.direction())
    let audio = try fixture.audio(in: fixturesDirectory)
    configuration.inputSampleRate = audio.sampleRate
    configuration.prompts = PromptBuilder(
        preserveNumbers: preserveNumbers, avoidsSlang: avoidsSlang, translationFirst: translationFirst
    )
    let pipeline = TranslationPipeline(model: model, voice: voice, configuration: configuration)

    let submitted = ContinuousClock.now
    await pipeline.submit(audio.samples)
    let (reading, timedOut) = await read(
        pipeline.events, of: fixture, submitted: submitted, waitForSpeech: waitForSpeech, timeout: timeout
    )
    await pipeline.stop()

    try Task.checkCancellation()
    let limit = String(format: "%g s", timeout.inSeconds)
    var result: FixtureResult
    switch reading {
    case .outcome(let outcome):
        result = outcome
    case .unspoken(let transcribed) where timedOut:
        result = transcribed
        result.detail = "speech timed out after \(limit)"
    case .nothing where timedOut:
        result = FixtureResult(fixture, status: .modelError)
        result.detail = "timed out after \(limit)"
        result.modelSeconds = elapsedSeconds(since: submitted)
    case .unspoken, .nothing:
        throw FixtureEvalError.noOutcome(fixture: fixture.id)
    }
    result.scoreNumber(against: fixture)
    return result
}

public func elapsedSeconds(since start: ContinuousClock.Instant) -> Double {
    start.duration(to: .now).inSeconds
}

extension FixtureResult {
    /// Scores whether the translation kept the fixture's number. A result without a
    /// translation, such as a model error, counts as the number lost.
    public mutating func scoreNumber(against fixture: Fixture) {
        numbersRight = FixtureEval.numbersRight(translation: translation ?? "", accepted: fixture.numbers ?? [])
    }
}

/// What reading a phrase's events gave.
enum Reading: Equatable, Sendable {
    /// The phrase's outcome, and its speech when waiting for it.
    case outcome(FixtureResult)
    /// A transcript whose speech hadn't finished when the reading stopped.
    case unspoken(FixtureResult)
    /// No outcome at all.
    case nothing
}

/// One of the two tasks racing in `read`.
private enum Racer: Sendable {
    case reader(Reading)
    case timer
}

/// Reads `events`, racing them against `timeout`. Whichever finishes first, the other
/// is cancelled, and a cancelled reader still hands back what it had, such as a
/// transcript whose speech was going on. `timedOut` is whether the timer finished first.
///
/// No task of the group outlives this call. The pipeline's own work can: a voice call
/// that ignores cancellation, or LiteRT-LM winding down, goes on briefly after `stop()`,
/// as the pipeline's contract allows.
private func read(
    _ events: AsyncStream<PipelineEvent>,
    of fixture: Fixture,
    submitted: ContinuousClock.Instant,
    waitForSpeech: Bool,
    timeout: Duration
) async -> (reading: Reading, timedOut: Bool) {
    await withTaskGroup(of: Racer.self) { group in
        group.addTask {
            .reader(await collectOutcome(of: fixture, in: events, submitted: submitted, waitForSpeech: waitForSpeech))
        }
        group.addTask {
            // A cancelled sleep ends here too. evaluate checks for cancellation before
            // it believes a timeout.
            try? await Task.sleep(for: timeout)
            return .timer
        }
        var reading = Reading.nothing
        var readerFinished = false
        var timedOut = false
        while let racer = await group.next() {
            group.cancelAll()
            switch racer {
            case .reader(let result):
                reading = result
                readerFinished = true
            case .timer:
                timedOut = !readerFinished
            }
        }
        return (reading, timedOut)
    }
}

/// Reads `events` until the phrase's outcome, and on until its speech is done when
/// `waitForSpeech` is set. Every outcome is timed from `submitted`. The events can end
/// first, as they do when the task is cancelled; a transcript whose speech was going on
/// then comes back as `.unspoken`.
///
/// With the translation first, speech can start, and even finish, before the transcript
/// arrives: it's counted once the transcript is in.
func collectOutcome(
    of fixture: Fixture,
    in events: AsyncStream<PipelineEvent>,
    submitted: ContinuousClock.Instant,
    waitForSpeech: Bool
) async -> Reading {
    func outcome(_ status: FixtureResult.Status, detail: String? = nil) -> FixtureResult {
        var result = FixtureResult(fixture, status: status)
        result.detail = detail
        result.modelSeconds = elapsedSeconds(since: submitted)
        return result
    }

    var transcribed: FixtureResult?
    // Speech from before the transcript: sentences with their time since submit, and skips.
    var earlySpeech: [(chunk: SpeechChunk, elapsed: Double)] = []
    var earlySkips = 0
    var speechDone = false
    for await event in events {
        switch event {
        case .transcript(let entry):
            var result = outcome(entry.isValid ? .ok : .invalid)
            result.heard = entry.source
            result.translation = entry.target
            result.similarity = similarity(entry.source, fixture.text)
            result.firstTokenSeconds = entry.firstTokenSeconds
            guard waitForSpeech else { return .outcome(result) }
            for early in earlySpeech { result.addSpeech(early.chunk, at: early.elapsed) }
            for _ in 0..<earlySkips { result.addSkippedSentence() }
            if speechDone { return .outcome(result) }
            transcribed = result
        case .speech(let chunk):
            let elapsed = elapsedSeconds(since: submitted)
            if transcribed != nil {
                transcribed?.addSpeech(chunk, at: elapsed)
            } else {
                earlySpeech.append((chunk, elapsed))
            }
        case .speechSkipped:
            if transcribed != nil {
                transcribed?.addSkippedSentence()
            } else {
                earlySkips += 1
            }
        case .speechDone:
            if let transcribed { return .outcome(transcribed) }
            speechDone = true
        case .noSpeech:
            return .outcome(outcome(.noSpeech))
        case .unintelligible(_, let raw):
            return .outcome(outcome(.unintelligible, detail: raw))
        case .modelError(_, let message):
            return .outcome(outcome(.modelError, detail: message))
        case .translating, .translation, .fatal:
            // `.fatal` only ever follows a `.modelError`, which has already returned.
            continue
        }
    }
    return transcribed.map(Reading.unspoken) ?? .nothing
}

private extension FixtureResult {
    /// Counts one spoken sentence. `elapsed` is the time since submit.
    mutating func addSpeech(_ chunk: SpeechChunk, at elapsed: Double) {
        firstAudioSeconds = firstAudioSeconds ?? elapsed
        synthesisSeconds = (synthesisSeconds ?? []) + [chunk.synthesisSeconds]
        audioSeconds = (audioSeconds ?? 0) + chunk.audio.durationSeconds
    }

    /// Counts one sentence the voice failed on.
    mutating func addSkippedSentence() {
        skippedSentences = (skippedSentences ?? 0) + 1
    }
}

private extension Duration {
    var inSeconds: Double {
        Double(components.seconds) + Double(components.attoseconds) * 1e-18
    }
}
