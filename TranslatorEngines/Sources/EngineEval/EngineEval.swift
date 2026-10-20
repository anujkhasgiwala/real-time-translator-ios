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
@main
struct EngineEval {
    static func main() async {
        do {
            try await run(Options.parse(Array(CommandLine.arguments.dropFirst())))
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
        let fixtures = try Fixture.all(in: options.fixtures)
            .filter { options.only.isEmpty || options.only.contains($0.id) }
        guard !fixtures.isEmpty else { throw UsageError(message: "no fixtures match --only") }

        let settings = options.settings
        let loadStart = ContinuousClock.now
        let model = try await LiteRTGemmaModel.load(
            modelURL: options.model,
            cacheDirectory: FileManager.default.temporaryDirectory
                .appendingPathComponent("engine-eval-cache/\(settings.backend.rawValue)"),
            settings: settings
        )
        let voice: any SpeechSynthesizer
        if let kokoro = options.kokoro {
            voice = try SherpaKokoroVoice(modelDirectory: kokoro, espeakData: kokoro.appendingPathComponent("espeak-ng-data"))
        } else {
            voice = SilentVoice()
        }
        let loadSeconds = elapsedSeconds(since: loadStart)
        let prompt = options.preserveNumbers ? "numbers" : "svc"
        let order = settings.audioFirst ? "audio-first" : "text-first"
        let seed = settings.seed.map(String.init) ?? "fresh per phrase"
        print("\(options.model.lastPathComponent)  backend=\(settings.backend.rawValue)  "
            + "activation=\(settings.activation.rawValue)  prompt=\(prompt)  order=\(order)  "
            + "seed=\(seed)  voice=\(options.kokoro == nil ? "none" : "kokoro")  load \(String(format: "%.1f", loadSeconds)) s\n")

        var results: [FixtureResult] = []
        for run in 1...options.repeatCount {
            if options.repeatCount > 1 {
                print("Run \(run) of \(options.repeatCount)")
            }
            for fixture in fixtures {
                var result = try await evaluate(
                    fixture,
                    in: options.fixtures,
                    model: model,
                    voice: voice,
                    preserveNumbers: options.preserveNumbers,
                    waitForSpeech: options.kokoro != nil
                )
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
                prompt: prompt,
                order: order,
                seed: settings.seed,
                voice: options.kokoro == nil ? "none" : "kokoro",
                loadSeconds: loadSeconds,
                results: results
            )
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            try encoder.encode(record).write(to: out)
            print("\nWrote \(out.path)")
        }
    }
}

/// Stands in for the voice when --kokoro isn't given, so only the model is measured.
struct SilentVoice: SpeechSynthesizer {
    func synthesize(_ text: String, language: Language) async throws -> SynthesizedAudio {
        SynthesizedAudio(samples: [], sampleRate: 24_000)
    }
}
