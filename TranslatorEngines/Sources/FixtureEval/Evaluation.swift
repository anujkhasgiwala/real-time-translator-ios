import Foundation
import TranslatorCore

public enum FixtureEvalError: Error, Equatable {
    /// fixtures.json names a language the app doesn't have.
    case unknownLanguage(String)
}

/// Runs one fixture through a fresh `TranslationPipeline`, so no context carries
/// over, and scores what comes back. engine-eval on the Mac and the app's
/// Diagnostics screen both use this, so their numbers can be compared directly.
///
/// With `waitForSpeech`, it also waits for the voice to finish the translation and
/// records when the first sentence was ready and how long synthesis took.
public func evaluate(
    _ fixture: Fixture,
    in fixturesDirectory: URL,
    model: any TranslationModel,
    voice: any SpeechSynthesizer,
    preserveNumbers: Bool,
    waitForSpeech: Bool = false
) async throws -> FixtureResult {
    guard let source = Language(rawValue: fixture.language) else {
        throw FixtureEvalError.unknownLanguage(fixture.language)
    }
    guard let target = Language(rawValue: fixture.target) else {
        throw FixtureEvalError.unknownLanguage(fixture.target)
    }
    let audio = try fixture.audio(in: fixturesDirectory)

    var configuration = TranslationPipeline.Configuration(direction: Direction(source: source, target: target))
    configuration.inputSampleRate = audio.sampleRate
    configuration.prompts = PromptBuilder(preserveNumbers: preserveNumbers)
    let pipeline = TranslationPipeline(model: model, voice: voice, configuration: configuration)
    let submitted = ContinuousClock.now
    await pipeline.submit(audio.samples)

    var result = FixtureResult(fixture, status: .noSpeech)
    events: for await event in pipeline.events {
        switch event {
        case .transcript(let entry):
            result = FixtureResult(fixture, status: entry.isValid ? .ok : .invalid)
            result.heard = entry.source
            result.translation = entry.target
            result.similarity = similarity(entry.source, fixture.text)
            result.firstTokenSeconds = entry.firstTokenSeconds
            result.modelSeconds = entry.modelSeconds
            if !waitForSpeech {
                break events
            }
        case .speech(let chunk):
            if result.firstAudioSeconds == nil {
                result.firstAudioSeconds = elapsedSeconds(since: submitted)
            }
            result.synthesisSeconds = (result.synthesisSeconds ?? []) + [chunk.synthesisSeconds]
            result.audioSeconds = (result.audioSeconds ?? 0) + chunk.audio.durationSeconds
        case .speechSkipped:
            result.skippedSentences = (result.skippedSentences ?? 0) + 1
        case .speechDone:
            break events
        case .noSpeech:
            result = FixtureResult(fixture, status: .noSpeech)
            break events
        case .unintelligible(_, let raw):
            result = FixtureResult(fixture, status: .unintelligible)
            result.detail = raw
            break events
        case .modelError(_, let message):
            result = FixtureResult(fixture, status: .modelError)
            result.detail = message
            break events
        default:
            continue events
        }
    }
    await pipeline.stop()
    result.numbersRight = numbersRight(translation: result.translation ?? "", accepted: fixture.numbers ?? [])
    return result
}

public func elapsedSeconds(since start: ContinuousClock.Instant) -> Double {
    let elapsed = start.duration(to: .now).components
    return Double(elapsed.seconds) + Double(elapsed.attoseconds) * 1e-18
}
