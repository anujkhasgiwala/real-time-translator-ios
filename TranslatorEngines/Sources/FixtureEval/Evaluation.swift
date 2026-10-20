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

/// Runs one fixture through a fresh `TranslationPipeline`, so no context carries
/// over, and scores what comes back. engine-eval on the Mac and the app's
/// Diagnostics screen both use this, so their numbers can be compared directly.
///
/// - **Speech:** with `waitForSpeech`, it also waits for the voice to finish the
///   translation, and records when the first sentence was ready and how long synthesis took.
/// - **Timing:** every outcome gets `modelSeconds`, measured from just before the phrase
///   is submitted. Failures too, so a slow one still counts in the medians.
/// - **Timeout:** `timeout` covers the whole fixture, from submit to the outcome, plus the
///   speech when waiting for it. A fixture that runs out of time comes back as a
///   `.modelError` that says so, with the time it took.
/// - **Errors:** it throws `FixtureEvalError` for a fixture it can't run or for events that
///   end without an outcome, and `CancellationError` when its task is cancelled, rather
///   than report an outcome it didn't see. The pipeline is stopped on every way out.
public func evaluate(
    _ fixture: Fixture,
    in fixturesDirectory: URL,
    model: any TranslationModel,
    voice: any SpeechSynthesizer,
    preserveNumbers: Bool,
    waitForSpeech: Bool = false,
    timeout: Duration = .seconds(60)
) async throws -> FixtureResult {
    var configuration = TranslationPipeline.Configuration(direction: try fixture.direction())
    let audio = try fixture.audio(in: fixturesDirectory)
    configuration.inputSampleRate = audio.sampleRate
    configuration.prompts = PromptBuilder(preserveNumbers: preserveNumbers)
    let pipeline = TranslationPipeline(model: model, voice: voice, configuration: configuration)

    let submitted = ContinuousClock.now
    await pipeline.submit(audio.samples)
    let ending = await firstEnding(
        of: fixture, in: pipeline.events, submitted: submitted, waitForSpeech: waitForSpeech, timeout: timeout
    )
    await pipeline.stop()

    try Task.checkCancellation()
    var result: FixtureResult
    switch ending {
    case .outcome(let outcome?):
        result = outcome
    case .outcome(nil):
        throw FixtureEvalError.noOutcome(fixture: fixture.id)
    case .timedOut:
        result = FixtureResult(fixture, status: .modelError)
        result.detail = "timed out after \(String(format: "%g", timeout.inSeconds)) s"
        result.modelSeconds = elapsedSeconds(since: submitted)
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

/// How the wait for a fixture's outcome ended.
private enum Ending: Sendable {
    /// The events gave the outcome, or ended without one (nil).
    case outcome(FixtureResult?)
    case timedOut
}

/// Races the events against `timeout`. The loser is cancelled, and both tasks have
/// finished by the time this returns, so nothing outlives `evaluate`.
private func firstEnding(
    of fixture: Fixture,
    in events: AsyncStream<PipelineEvent>,
    submitted: ContinuousClock.Instant,
    waitForSpeech: Bool,
    timeout: Duration
) async -> Ending {
    await withTaskGroup(of: Ending.self) { group in
        group.addTask {
            .outcome(await collectOutcome(of: fixture, in: events, submitted: submitted, waitForSpeech: waitForSpeech))
        }
        group.addTask {
            // A cancelled sleep ends here too. evaluate checks for cancellation before
            // it believes a timeout.
            try? await Task.sleep(for: timeout)
            return .timedOut
        }
        defer { group.cancelAll() }
        return await group.next() ?? .outcome(nil)
    }
}

/// Reads `events` until the phrase's outcome, and on until its speech is done when
/// `waitForSpeech` is set. Every outcome is timed from `submitted`. Nil when the events
/// end first, as they do when the task is cancelled.
func collectOutcome(
    of fixture: Fixture,
    in events: AsyncStream<PipelineEvent>,
    submitted: ContinuousClock.Instant,
    waitForSpeech: Bool
) async -> FixtureResult? {
    func outcome(_ status: FixtureResult.Status, detail: String? = nil) -> FixtureResult {
        var result = FixtureResult(fixture, status: status)
        result.detail = detail
        result.modelSeconds = elapsedSeconds(since: submitted)
        return result
    }

    var transcribed: FixtureResult?
    for await event in events {
        switch event {
        case .transcript(let entry):
            var result = outcome(entry.isValid ? .ok : .invalid)
            result.heard = entry.source
            result.translation = entry.target
            result.similarity = similarity(entry.source, fixture.text)
            result.firstTokenSeconds = entry.firstTokenSeconds
            guard waitForSpeech else { return result }
            transcribed = result
        case .speech(let chunk):
            transcribed?.addSpeech(chunk, at: elapsedSeconds(since: submitted))
        case .speechSkipped:
            transcribed?.addSkippedSentence()
        case .speechDone:
            return transcribed
        case .noSpeech:
            return outcome(.noSpeech)
        case .unintelligible(_, let raw):
            return outcome(.unintelligible, detail: raw)
        case .modelError(_, let message):
            return outcome(.modelError, detail: message)
        case .translating, .fatal:
            // `.fatal` only ever follows a `.modelError`, which has already returned.
            continue
        }
    }
    // A transcript without its speech is no outcome either: its speech timings would be short.
    return nil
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
