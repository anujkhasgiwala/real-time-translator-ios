import FixtureEval
import Foundation
import GemmaEngine

struct UsageError: Error {
    let message: String
}

/// Thrown by `Options.parse` for --help or -h: the usage goes to stdout, and the exit
/// status is 0.
struct HelpRequested: Error {}

/// engine-eval's command line.
struct Options {
    static let usage = """
        usage: engine-eval --model <file.litertlm> --fixtures <dir> [options]
          --backend cpu|gpu                       default: cpu
          --activation automatic|float16|float32  default: automatic
          --svc-prompt                            the svc's exact prompt, without the NUMBERS directive
          --svc-dialect                           the svc's DIALECT ALIGNMENT directive, which favors idioms
          --translation-first                     ask for the translation line before the transcript, as the app does
          --temperature <t>                       sampling temperature (default: 1.0)
          --audio-first                           send the audio before the text
          --seed <n>                              fixed sampler seed (default: a fresh one per phrase)
          --only <id,id,...>                      run only these fixtures
          --repeat <n>                            run every fixture n times (default: 1)
          --kokoro <dir>                          also speak with Kokoro and time it (model files and espeak-ng-data/)
          --no-warmup                             skip the untimed warm-up phrase before the run
          --cache <dir>                           LiteRT-LM's cache (default: ~/Library/Caches/engine-eval/<backend>)
          --out <file.json>                       also write every result as JSON
          -h, --help                              show this help
        """

    var model: URL
    var fixtures: URL
    var settings: LiteRTGemmaModel.Settings
    var preserveNumbers = true
    var avoidsSlang = true
    var translationFirst = false
    var only: Set<String> = []
    var repeatCount = 1
    var kokoro: URL?
    var warmup = true
    var cache: URL
    var out: URL?

    static func parse(_ arguments: [String]) throws -> Options {
        var model: URL?
        var fixtures: URL?
        var settings = LiteRTGemmaModel.Settings()
        settings.backend = .cpu  // the phone uses the GPU; on the Mac, the CPU is the reference
        var preserveNumbers = true
        var avoidsSlang = true
        var translationFirst = false
        var only: Set<String> = []
        var repeatCount = 1
        var kokoro: URL?
        var warmup = true
        var cache: URL?
        var out: URL?

        var rest = arguments[...]
        func value(of flag: String) throws -> String {
            guard let value = rest.popFirst() else { throw UsageError(message: "\(flag) needs a value") }
            return value
        }
        while let flag = rest.popFirst() {
            switch flag {
            case "--help", "-h":
                throw HelpRequested()
            case "--model":
                model = URL(fileURLWithPath: try value(of: flag))
            case "--fixtures":
                fixtures = URL(fileURLWithPath: try value(of: flag))
            case "--backend":
                let name = try value(of: flag)
                guard let backend = LiteRTGemmaModel.Settings.Backend(rawValue: name) else {
                    throw UsageError(message: "unknown backend \(name)")
                }
                settings.backend = backend
            case "--activation":
                let name = try value(of: flag)
                guard let activation = LiteRTGemmaModel.Settings.Activation(rawValue: name) else {
                    throw UsageError(message: "unknown activation \(name)")
                }
                settings.activation = activation
            case "--svc-prompt":
                preserveNumbers = false
                avoidsSlang = false
            case "--svc-dialect":
                avoidsSlang = false
            case "--translation-first":
                translationFirst = true
            case "--temperature":
                let text = try value(of: flag)
                guard let temperature = Float(text), temperature >= 0 else {
                    throw UsageError(message: "--temperature needs a number of at least 0")
                }
                settings.temperature = temperature
            case "--audio-first":
                settings.audioFirst = true
            case "--seed":
                let text = try value(of: flag)
                guard let seed = Int32(text), seed >= 0 else {
                    throw UsageError(message: "--seed needs a whole number from 0 to \(Int32.max)")
                }
                settings.seed = seed
            case "--only":
                let ids = try value(of: flag).split(separator: ",")
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                    .filter { !$0.isEmpty }
                // An empty list would run every fixture, which nobody typing --only means.
                guard !ids.isEmpty else { throw UsageError(message: "--only needs at least one fixture id") }
                only = Set(ids)
            case "--repeat":
                let text = try value(of: flag)
                guard let count = Int(text), count >= 1 else {
                    throw UsageError(message: "--repeat needs a whole number of at least 1")
                }
                repeatCount = count
            case "--kokoro":
                kokoro = URL(fileURLWithPath: try value(of: flag))
            case "--no-warmup":
                warmup = false
            case "--cache":
                cache = URL(fileURLWithPath: try value(of: flag))
            case "--out":
                out = URL(fileURLWithPath: try value(of: flag))
            default:
                throw UsageError(message: "unknown option \(flag)")
            }
        }
        guard let model, let fixtures else {
            throw UsageError(message: "--model and --fixtures are required")
        }
        return Options(
            model: model,
            fixtures: fixtures,
            settings: settings,
            preserveNumbers: preserveNumbers,
            avoidsSlang: avoidsSlang,
            translationFirst: translationFirst,
            only: only,
            repeatCount: repeatCount,
            kokoro: kokoro,
            warmup: warmup,
            cache: cache ?? defaultCache(for: settings.backend),
            out: out
        )
    }

    /// The prompt, as the header and the record name it.
    var promptName: String {
        let name = switch (preserveNumbers, avoidsSlang) {
        case (false, false): "svc"
        case (true, false): "numbers"
        case (_, true): "everyday"
        }
        return translationFirst ? name + "+translation-first" : name
    }
    /// The order of the user message's parts, as the header and the record name it.
    var orderName: String { settings.audioFirst ? "audio-first" : "text-first" }
    /// The voice, as the header and the record name it.
    var voiceName: String { kokoro == nil ? "none" : "kokoro" }

    /// The fixtures to run, in file order: all of them, or the ones --only names. An id
    /// that isn't in fixtures.json is a usage error, so a typo can't quietly shrink the run.
    func selectedFixtures(from all: [Fixture]) throws -> [Fixture] {
        guard !only.isEmpty else { return all }
        let unknown = only.subtracting(all.map(\.id)).sorted()
        guard unknown.isEmpty else {
            throw UsageError(message: "--only names fixtures that aren't in fixtures.json: \(unknown.joined(separator: ", "))")
        }
        return all.filter { only.contains($0.id) }
    }

    /// ~/Library/Caches/engine-eval/<backend>. LiteRT-LM keeps a gigabyte or more per
    /// model there, so it belongs where macOS expects caches, not in the temporary folder,
    /// which ignores TMPDIR and gets purged.
    private static func defaultCache(for backend: LiteRTGemmaModel.Settings.Backend) -> URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("engine-eval/\(backend.rawValue)")
    }
}
