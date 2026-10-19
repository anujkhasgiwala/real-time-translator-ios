import Foundation
import Testing
@testable import EngineEval

@Suite struct OptionsTests {
    @Test func defaultsToTheCPUAndTheAppsPrompt() throws {
        let options = try Options.parse(["--model", "m.litertlm", "--fixtures", "Fixtures"])
        #expect(options.model.lastPathComponent == "m.litertlm")
        #expect(options.settings.backend == .cpu)
        #expect(options.settings.activation == .automatic)
        #expect(options.settings.seed == nil)
        #expect(options.preserveNumbers)
        #expect(options.only.isEmpty)
        #expect(options.repeatCount == 1)
        #expect(options.kokoro == nil)
        #expect(options.out == nil)
    }

    @Test func readsEveryOption() throws {
        let options = try Options.parse([
            "--model", "m", "--fixtures", "f", "--backend", "gpu", "--activation", "float32",
            "--svc-prompt", "--audio-first", "--seed", "42", "--only", "en-01,it-08", "--repeat", "5",
            "--kokoro", "voices", "--out", "r.json",
        ])
        #expect(options.settings.backend == .gpu)
        #expect(options.settings.activation == .float32)
        #expect(!options.preserveNumbers)
        #expect(options.settings.audioFirst)
        #expect(options.settings.seed == 42)
        #expect(options.only == ["en-01", "it-08"])
        #expect(options.repeatCount == 5)
        #expect(options.kokoro?.lastPathComponent == "voices")
        #expect(options.out?.lastPathComponent == "r.json")
    }

    @Test func rejectsBadInput() {
        let required = ["--model", "m", "--fixtures", "f"]
        #expect(throws: UsageError.self) { try Options.parse(["--fixtures", "f"]) }
        #expect(throws: UsageError.self) { try Options.parse(required + ["--backend", "tpu"]) }
        #expect(throws: UsageError.self) { try Options.parse(required + ["--seed", "-1"]) }
        #expect(throws: UsageError.self) { try Options.parse(required + ["--seed"]) }
        #expect(throws: UsageError.self) { try Options.parse(required + ["--repeat", "0"]) }
        #expect(throws: UsageError.self) { try Options.parse(required + ["--verbose"]) }
    }
}
