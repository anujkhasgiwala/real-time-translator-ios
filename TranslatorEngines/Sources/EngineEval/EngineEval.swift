import FixtureEval
import Foundation
import GemmaEngine
import KokoroEngine
import TranslatorCore

/// engine-eval runs the audio fixtures through the app's TranslationPipeline with
/// Gemma 4 on LiteRT-LM. It reports, per language:
/// - whether the answer came back in the two-line format;
/// - how close the transcript is to what was said;
/// - whether numbers survived the translation;
/// - the latency.
///
/// It's the Swift counterpart of tools/mac-eval: same fixtures, but through the
/// app's own code. The evaluation and scoring live in FixtureEval, which the app's
/// Diagnostics screen shares.
///
/// Its similarity isn't comparable with score.py's. That script uses difflib's ratio
/// rather than an edit distance, and its punctuation strip breaks Devanagari vowel
/// signs, so the same Hindi transcript scores differently. In both, a number heard
/// right but spelled out ("seven forty-five" for "7:45") lowers similarity.
@main
struct EngineEval {
    static func main() async {
        setvbuf(stdout, nil, _IOLBF, 0)  // line by line into a pipe too, so progress shows as it happens
        do {
            try await run(Options.parse(Array(CommandLine.arguments.dropFirst())))
        } catch is HelpRequested {
            print(Options.usage)
        } catch let error as UsageError {
            FileHandle.standardError.write(Data("engine-eval: \(error.message)\n\n\(Options.usage)\n".utf8))
            exit(2)
        } catch {
            FileHandle.standardError.write(Data("engine-eval: \(error)\n".utf8))
            exit(1)
        }
    }

    static func run(_ options: Options) async throws {
        let environment = RunEnvironment.current()
        let fixtures = try options.selectedFixtures(from: Fixture.all(in: options.fixtures))
        guard !fixtures.isEmpty else { throw RunError("\(options.fixtures.path)/fixtures.json lists no fixtures") }
        try checkBeforeLoading(fixtures, options)

        let settings = options.settings
        let modelStart = ContinuousClock.now
        let model = try await LiteRTGemmaModel.load(modelURL: options.model, cacheDirectory: options.cache, settings: settings)
        let modelLoadSeconds = elapsedSeconds(since: modelStart)
        let voice: any SpeechSynthesizer
        var voiceLoadSeconds: Double?
        if let kokoro = options.kokoro {
            let voiceStart = ContinuousClock.now
            voice = try SherpaKokoroVoice(modelDirectory: kokoro, espeakData: kokoro.appendingPathComponent("espeak-ng-data"))
            voiceLoadSeconds = elapsedSeconds(since: voiceStart)
        } else {
            voice = SilentVoice()
        }
        print(header(options, modelLoadSeconds: modelLoadSeconds, voiceLoadSeconds: voiceLoadSeconds))
        if options.warmup {
            // A cold first phrase pages in the weights, which would skew a small run.
            let start = ContinuousClock.now
            _ = try await evaluateKeepingGoing(fixtures[0], options: options, model: model, voice: voice)
            print("warm-up \(String(format: "%.1f", elapsedSeconds(since: start))) s")
        }
        print("")

        var results: [FixtureResult] = []
        for run in 1...options.repeatCount {
            if options.repeatCount > 1 {
                print("Run \(run) of \(options.repeatCount)")
            }
            for fixture in fixtures {
                var result = try await evaluateKeepingGoing(fixture, options: options, model: model, voice: voice)
                result.run = run
                print(result.line)
                results.append(result)
            }
        }
        print("")
        summary(of: results).forEach { print($0) }

        if let out = options.out {
            let record = RunRecord(
                environment: environment,
                model: options.model.lastPathComponent,
                backend: settings.backend.rawValue,
                activation: settings.activation.rawValue,
                prompt: options.promptName,
                order: options.orderName,
                seed: settings.seed,
                voice: options.voiceName,
                loadSeconds: modelLoadSeconds,
                voiceLoadSeconds: voiceLoadSeconds,
                results: results
            )
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            try encoder.encode(record).write(to: out, options: .atomic)
            print("\nWrote \(out.path)")
        }
    }

    /// The run's first line: the model, its settings, and the load times, the voice's
    /// apart from the model's.
    static func header(_ options: Options, modelLoadSeconds: Double, voiceLoadSeconds: Double?) -> String {
        let settings = options.settings
        var header = "\(options.model.lastPathComponent)  backend=\(settings.backend.rawValue)  "
            + "activation=\(settings.activation.rawValue)  prompt=\(options.promptName)  order=\(options.orderName)  "
            + "temperature=\(settings.temperature)  "
            + "seed=\(settings.seed.map(String.init) ?? "fresh per phrase")  voice=\(options.voiceName)  "
            + "model load \(String(format: "%.1f", modelLoadSeconds)) s"
        if let voiceLoadSeconds {
            header += "  voice load \(String(format: "%.1f", voiceLoadSeconds)) s"
        }
        return header
    }

    /// Checks what would otherwise stop the run partway, before the model takes seconds to
    /// load: every fixture can run, --kokoro has the voice's files, and --out names a file
    /// in a directory that exists.
    static func checkBeforeLoading(_ fixtures: [Fixture], _ options: Options) throws {
        for fixture in fixtures {
            try fixture.validate(in: options.fixtures)
        }
        if let kokoro = options.kokoro {
            guard isDirectory(kokoro) else { throw RunError("--kokoro: there's no directory \(kokoro.path)") }
            // Only whether they're there: the voice checks their sizes when it starts.
            for name in ["model.onnx", "voices.bin", "tokens.txt", "espeak-ng-data"] {
                let file = kokoro.appendingPathComponent(name)
                guard FileManager.default.fileExists(atPath: file.path) else { throw RunError("--kokoro: \(file.path) is missing") }
            }
        }
        if let out = options.out {
            let directory = out.deletingLastPathComponent()
            guard isDirectory(directory) else { throw RunError("--out: there's no directory \(directory.path)") }
            guard !isDirectory(out) else { throw RunError("--out: \(out.path) is a directory, not a file") }
        }
    }

    private static func isDirectory(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    /// Evaluates one fixture. Events that end without an outcome become a model error
    /// rather than an error thrown, so one stuck phrase doesn't throw away a long run.
    static func evaluateKeepingGoing(
        _ fixture: Fixture,
        options: Options,
        model: any TranslationModel,
        voice: any SpeechSynthesizer
    ) async throws -> FixtureResult {
        let start = ContinuousClock.now
        do {
            return try await evaluate(
                fixture,
                in: options.fixtures,
                model: model,
                voice: voice,
                preserveNumbers: options.preserveNumbers,
                avoidsSlang: options.avoidsSlang,
                translationFirst: options.translationFirst,
                waitForSpeech: options.kokoro != nil
            )
        } catch let error as FixtureEvalError {
            guard case .noOutcome = error else { throw error }
            var result = FixtureResult(fixture, status: .modelError)
            result.detail = "\(error)"
            result.modelSeconds = elapsedSeconds(since: start)
            result.scoreNumber(against: fixture)
            return result
        }
    }
}

/// A problem with the run's inputs, reported without the usage text.
struct RunError: Error, CustomStringConvertible {
    let description: String

    init(_ description: String) {
        self.description = description
    }
}

/// Stands in for the voice when --kokoro isn't given, so only the model is measured.
struct SilentVoice: SpeechSynthesizer {
    func synthesize(_ text: String, language: Language) async throws -> SynthesizedAudio {
        SynthesizedAudio(samples: [], sampleRate: 24_000)
    }
}
