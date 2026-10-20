import FixtureEval
import Foundation
import Testing
@testable import EngineEval

/// The repo's Fixtures, found from this file's location.
private let repoFixtures = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()  // EngineEvalTests
    .deletingLastPathComponent()  // Tests
    .deletingLastPathComponent()  // TranslatorEngines
    .deletingLastPathComponent()  // repo root
    .appendingPathComponent("Fixtures")

/// $TMPDIR when it's set, so a run can be kept out of the system's temporary folder:
/// Foundation's `temporaryDirectory` ignores it.
private let temporaryDirectory = ProcessInfo.processInfo.environment["TMPDIR"].map { URL(fileURLWithPath: $0, isDirectory: true) }
    ?? FileManager.default.temporaryDirectory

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
        #expect(options.warmup)
        #expect(options.out == nil)
    }

    @Test func readsEveryOption() throws {
        let options = try Options.parse([
            "--model", "m", "--fixtures", "f", "--backend", "gpu", "--activation", "float32",
            "--svc-prompt", "--audio-first", "--seed", "42", "--only", "en-01,it-08", "--repeat", "5",
            "--kokoro", "voices", "--no-warmup", "--cache", "litert", "--out", "r.json",
        ])
        #expect(options.settings.backend == .gpu)
        #expect(options.settings.activation == .float32)
        #expect(!options.preserveNumbers)
        #expect(options.settings.audioFirst)
        #expect(options.settings.seed == 42)
        #expect(options.only == ["en-01", "it-08"])
        #expect(options.repeatCount == 5)
        #expect(options.kokoro?.lastPathComponent == "voices")
        #expect(!options.warmup)
        #expect(options.cache.lastPathComponent == "litert")
        #expect(options.out?.lastPathComponent == "r.json")
    }

    @Test func theCacheDefaultsToTheUsersCachesFolderPerBackend() throws {
        let caches = try #require(FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first)
        let cpu = try Options.parse(["--model", "m", "--fixtures", "f"])
        #expect(cpu.cache == caches.appendingPathComponent("engine-eval/cpu"))
        let gpu = try Options.parse(["--model", "m", "--fixtures", "f", "--backend", "gpu"])
        #expect(gpu.cache == caches.appendingPathComponent("engine-eval/gpu"))
    }

    @Test func helpCanBeAskedForEitherWayWithoutTheRequiredOptions() {
        #expect(throws: HelpRequested.self) { try Options.parse(["--help"]) }
        #expect(throws: HelpRequested.self) { try Options.parse(["--fixtures", "f", "-h"]) }
        for option in ["--cache <dir>", "--no-warmup", "--help"] {
            #expect(Options.usage.contains(option), "usage doesn't mention \(option)")
        }
    }

    @Test func rejectsBadInput() {
        let required = ["--model", "m", "--fixtures", "f"]
        #expect(throws: UsageError.self) { try Options.parse(["--fixtures", "f"]) }
        #expect(throws: UsageError.self) { try Options.parse(required + ["--backend", "tpu"]) }
        #expect(throws: UsageError.self) { try Options.parse(required + ["--seed", "-1"]) }
        #expect(throws: UsageError.self) { try Options.parse(required + ["--seed"]) }
        #expect(throws: UsageError.self) { try Options.parse(required + ["--repeat", "0"]) }
        #expect(throws: UsageError.self) { try Options.parse(required + ["--verbose"]) }
        #expect(throws: UsageError.self) { try Options.parse(required + ["--cache"]) }
        // An empty --only would otherwise quietly run every fixture.
        #expect(throws: UsageError.self) { try Options.parse(required + ["--only", ""]) }
        #expect(throws: UsageError.self) { try Options.parse(required + ["--only", " , "]) }
    }
}

@Suite struct FixtureSelectionTests {
    let all: [Fixture]

    init() throws {
        all = try Fixture.all(in: repoFixtures)
    }

    @Test func withoutOnlyEveryFixtureRuns() throws {
        let options = try Options.parse(["--model", "m", "--fixtures", "f"])
        #expect(try options.selectedFixtures(from: all) == all)
    }

    @Test func onlyKeepsTheFileOrder() throws {
        let options = try Options.parse(["--model", "m", "--fixtures", "f", "--only", "it-08, hi-08,en-05"])
        #expect(try options.selectedFixtures(from: all).map(\.id) == ["en-05", "hi-08", "it-08"])
    }

    @Test func anUnknownIDIsAUsageErrorThatNamesIt() throws {
        // A typo used to run only the ids that matched.
        let options = try Options.parse(["--model", "m", "--fixtures", "f", "--only", "en-05,hi-8,xx-99"])
        let error = #expect(throws: UsageError.self) { try options.selectedFixtures(from: all) }
        #expect(error?.message.hasSuffix("hi-8, xx-99") == true, "\(error?.message ?? "")")
    }
}

@Suite struct PreflightTests {
    @Test func whatWouldStopTheRunIsFoundBeforeTheModelLoads() throws {
        let fixtures = try Fixture.all(in: repoFixtures)
        var options = try Options.parse(["--model", "m", "--fixtures", repoFixtures.path])
        options.out = temporaryDirectory.appendingPathComponent("engine-eval-test.json")
        try EngineEval.checkBeforeLoading(fixtures, options)

        options.out = URL(fileURLWithPath: "/no/such/directory/r.json")
        let error = #expect(throws: RunError.self) { try EngineEval.checkBeforeLoading(fixtures, options) }
        #expect(error?.description.contains("/no/such/directory") == true)
        options.out = temporaryDirectory
        #expect(throws: RunError.self) { try EngineEval.checkBeforeLoading(fixtures, options) }

        options.out = nil
        let unrecorded = try JSONDecoder().decode(Fixture.self, from: Data("""
            {"id": "en-99", "language": "English", "voice": "Samantha", "target": "Spanish", "text": "Hello."}
            """.utf8))
        #expect(throws: FixtureEvalError.self) { try EngineEval.checkBeforeLoading(fixtures + [unrecorded], options) }
    }

    @Test func aKokoroDirectoryMissingItsFilesIsFoundBeforeTheModelLoads() throws {
        let fixtures = try Fixture.all(in: repoFixtures)
        var options = try Options.parse(["--model", "m", "--fixtures", repoFixtures.path])
        let kokoro = temporaryDirectory.appendingPathComponent("engine-eval-kokoro-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: kokoro) }

        options.kokoro = kokoro
        var error = #expect(throws: RunError.self) { try EngineEval.checkBeforeLoading(fixtures, options) }
        #expect(error?.description == "--kokoro: there's no directory \(kokoro.path)")

        try FileManager.default.createDirectory(at: kokoro.appendingPathComponent("espeak-ng-data"), withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: kokoro.appendingPathComponent("model.onnx").path, contents: Data())
        error = #expect(throws: RunError.self) { try EngineEval.checkBeforeLoading(fixtures, options) }
        #expect(error?.description == "--kokoro: \(kokoro.appendingPathComponent("voices.bin").path) is missing")

        for name in ["voices.bin", "tokens.txt"] {
            FileManager.default.createFile(atPath: kokoro.appendingPathComponent(name).path, contents: Data())
        }
        try EngineEval.checkBeforeLoading(fixtures, options)  // sizes are the voice's own check
    }
}

@Suite struct HeaderTests {
    @Test func theModelsAndTheVoicesLoadTimesShowApart() throws {
        let spoken = try Options.parse(["--model", "m.litertlm", "--fixtures", "f", "--kokoro", "k"])
        let header = EngineEval.header(spoken, modelLoadSeconds: 1.23, voiceLoadSeconds: 0.4)
        #expect(header.hasPrefix("m.litertlm  backend=cpu  "), "\(header)")
        #expect(header.hasSuffix("voice=kokoro  model load 1.2 s  voice load 0.4 s"), "\(header)")
        let silent = try Options.parse(["--model", "m.litertlm", "--fixtures", "f"])
        #expect(EngineEval.header(silent, modelLoadSeconds: 1.23, voiceLoadSeconds: nil).hasSuffix("voice=none  model load 1.2 s"))
    }
}
