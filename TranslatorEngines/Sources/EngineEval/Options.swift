import Foundation
import GemmaEngine

struct UsageError: Error {
    let message: String
}

/// engine-eval's command line.
struct Options {
    static let usage = """
        usage: engine-eval --model <file.litertlm> --fixtures <dir> [options]
          --backend cpu|gpu                       default: cpu
          --activation automatic|float16|float32  default: automatic
          --svc-prompt                            the svc's exact prompt, without the NUMBERS directive
          --audio-first                           send the audio before the text
          --seed <n>                              fixed sampler seed (default: a fresh one per phrase)
          --only <id,id,...>                      run only these fixtures
          --repeat <n>                            run every fixture n times (default: 1)
          --kokoro <dir>                          also speak with Kokoro and time it (model files and espeak-ng-data/)
          --out <file.json>                       also write every result as JSON
        """

    var model: URL
    var fixtures: URL
    var settings: LiteRTGemmaModel.Settings
    var preserveNumbers = true
    var only: Set<String> = []
    var repeatCount = 1
    var kokoro: URL?
    var out: URL?

    static func parse(_ arguments: [String]) throws -> Options {
        var model: URL?
        var fixtures: URL?
        var settings = LiteRTGemmaModel.Settings()
        settings.backend = .cpu  // the phone uses the GPU; on the Mac, the CPU is the reference
        var preserveNumbers = true
        var only: Set<String> = []
        var repeatCount = 1
        var kokoro: URL?
        var out: URL?

        var rest = arguments[...]
        func value(of flag: String) throws -> String {
            guard let value = rest.popFirst() else { throw UsageError(message: "\(flag) needs a value") }
            return value
        }
        while let flag = rest.popFirst() {
            switch flag {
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
            case "--audio-first":
                settings.audioFirst = true
            case "--seed":
                let text = try value(of: flag)
                guard let seed = Int32(text), seed >= 0 else {
                    throw UsageError(message: "--seed needs a whole number from 0 to \(Int32.max)")
                }
                settings.seed = seed
            case "--only":
                only = Set(try value(of: flag).split(separator: ",").map(String.init))
            case "--repeat":
                let text = try value(of: flag)
                guard let count = Int(text), count >= 1 else {
                    throw UsageError(message: "--repeat needs a whole number of at least 1")
                }
                repeatCount = count
            case "--kokoro":
                kokoro = URL(fileURLWithPath: try value(of: flag))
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
            only: only,
            repeatCount: repeatCount,
            kokoro: kokoro,
            out: out
        )
    }
}
