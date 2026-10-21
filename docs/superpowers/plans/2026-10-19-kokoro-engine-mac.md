# Kokoro Voice on the Mac Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Speak translations with Kokoro through the app's own code on the Mac. This adds the sherpa-onnx adapter (`SherpaKokoroVoice`), a test of the whole phone flow (audio in, Gemma, Kokoro, audio out) in one process, and speech timing in the shared fixture evaluation and `engine-eval`.

**Architecture:**
- **`KokoroEngine` target:** a new target in the TranslatorEngines package, holding `SherpaKokoroVoice`. It implements TranslatorCore's `SpeechSynthesizer` on sherpa-onnx 1.13.8.
- **Runs on the Mac:** sherpa-onnx's Swift package ships a macOS slice as well as the iOS one, so the voice is tested with the real Kokoro model using only the Command Line Tools.
- **Linking:** LiteRT-LM ships as a dynamic framework, and sherpa-onnx and onnxruntime as static libraries. They link and run together in one binary without clashes; this was checked on 2026-10-19.

**Tech Stack:**
- Swift 6.4 (Swift 6 language mode) and Swift Testing.
- sherpa-onnx 1.13.8 (`sherpa-onnx` product, static), with onnxruntime 1.28.2.
- Kokoro `kokoro-multi-lang-v1_0` (fp32).

**Spec:** `docs/superpowers/specs/2026-10-18-ios-on-device-translator-design.md`, sections 4 (stage 2), 7 (voices), 9 and 13.

**Prerequisites:**
- `docs/superpowers/plans/2026-10-19-gemma-engine-mac.md`, which provides GemmaEngine, FixtureEval and engine-eval.
- `docs/superpowers/plans/2026-10-19-model-downloads.md`, which provides ModelStore. Its `ModelCatalog.kokoro` gives the pinned file sizes that the voice checks.

**Status:** Done. All 3 tasks have landed (4a43f80, 9604439 and eef5191, after 2db3048 corrected Task 2), and three rounds of review follow-ups changed their code afterwards:
- 74f645e, bae64f3, 3535778 and b6df0dd, where `synthesize` splits long text into pieces by the phoneme tokens each character can cost, including words espeak-ng spells out, because sherpa-onnx ends the process on a chunk of 510 tokens or more;
- 3cc55ca and 30e1e7e, where the file check follows links, names a missing voice, takes its paths from `ModelCatalog.kokoro`, and says what it doesn't catch;
- db82c2e and 9e2c977, which tidy the tests and share one voice between the real-voice tests;
- 35a95c5, 4346dc9 and b5a5eba, where a one-letter Latin word weighs as spelled out (102 lone "u"s ended the process), the docs say that what has to hold is at most 509 tokens in one call, clock times are rewritten for the voice, and `KokoroError` has sentences the Setup screen can show.

The test counts under "Done when" are the plan's: the suites have grown since, so a run now shows more. Task 3's FixtureEval and engine-eval code changed again in the follow-ups listed in the Gemma plan's status. The repo, not the code blocks below, is the reference for every file. Don't re-run a task: its "Create" steps would undo those follow-ups.

---

## Ground rules

- **Repo:** `/Users/akhasgiwala/Personal/Projects/translator/real-time-translator-ios`. It is a local git repo with **no remote**. Never add a remote and never push.
- **Commits:** plain messages, with no AI-attribution lines or trailers.
- **Running tests:** use `scripts/test-engines.sh`. Extra arguments go to `swift test`.
- **Real-model tests are opt-in:**
  - `KOKORO_DIR` points at a folder with `model.onnx`, `voices.bin`, `tokens.txt` and `espeak-ng-data/`. That is the layout `scripts/fetch-kokoro.sh <dir>` creates.
  - `GEMMA_MODEL` points at `gemma-4-E2B-it.litertlm`.
- **sherpa-onnx traps this design handles:**
  - **Some bad files end the process.**
    - In 1.13.8 a missing `model.onnx`, `voices.bin` or `tokens.txt`, or a missing espeak-ng folder, is harmless. sherpa-onnx returns no engine, which `SherpaKokoroVoice` would report as `engineFailed`. Its own check gets there first and throws `missingFile`.
    - The real killers are a `model.onnx` that ONNX Runtime can't parse (an uncaught `Ort::Exception`), a `voices.bin` of the wrong size, and espeak-ng data that fails its version check.
    - `SherpaKokoroVoice` checks that each file exists at its pinned size. That catches missing and truncated files only: a zero-filled `model.onnx` of exactly the right size passes and ends the process. So the model directory must be one that `ModelStore` has verified by size and SHA-256 (`isReady`).
  - **Run-on text, long numbers and spelled-out words end the process.**
    - sherpa-onnx cuts a call's phonemes into chunks of at most 509 tokens, but a `.` adds two, so a chunk can come to 510. It then merges any run of fewer than 5 ids, which is one or two tokens, into the one before it, without checking the size.
    - A run of 510 tokens or more hits `if (len >= dim0) SHERPA_ONNX_EXIT(-1)` in `OfflineTtsKokoroModel::Run`, and the process exits ("Bad things happened! 510 vs 510"). 465 characters with no `.!?` were enough. So were 58 characters of numbers: "1234567890 1234567890 1234567890 1234567890 12345678 dolla" is 510 tokens in English. So were 127 characters of "zzz" repeated 32 times, which is 511 tokens in Spanish, and 102 lone "u"s followed by a period, 204 characters, which is 511 in English.
    - **What has to hold is at most 509 tokens in one call.** Up to that a call isn't chunked, and a merge only joins runs of the same call, so it can't make a run of 510. Tokens can't be counted before the call, so `synthesize` weighs each character by the most tokens it can cost, and splits text of more than 250 weight into pieces: after `,` `;` or `:`, else at a space, else inside a very long word. It speaks them in order and joins the audio. Ordinary text of up to 250 characters goes through in one call, apart from the weight of its one-letter words.
    - The weights were measured with sherpa-onnx's token log, in all five voices. In the kinds of text measured a unit of weight cost at most about 1.8 tokens, and 509 tokens for 250 is 2.04 a unit, which is the margin. They are a margin on those kinds of text, not a bound:
      - 1 for Latin letters, spaces and sentence punctuation, which cost 0.9 to 1.5 tokens a character (the most for accented names, German words and Latin words in the Hindi voice);
      - 10 for each letter of a Latin word that espeak-ng spells out, which costs up to 9.5 tokens a letter ("w"; "x" and "z" 4 to 6; "hmm", "shhh" and "brrr" 2.7 to 4.3; initialisms 2 to 4). A Latin word is a run of Latin letters, digits and apostrophes, and it's spelled out when it is a single letter, has no vowel (`y` counts, and so do accented vowels), is all capitals with two letters or more, or has a digit in it. A single letter is spelled out in every language, with no list of the real one-letter words: a lone letter and its space cost 0 to 4 tokens for "a", "e", "i" and "o", 2 to 9 for "u" and "y", and up to 20 for an accented one ("ê" in French), which is 11 weight. So each one-letter word counts for 10 though most cost little. One long word is safe, because espeak-ng stops at about 190 tokens, but many short ones are not;
      - 3 for Devanagari, which costs 2.1 to 2.5 a character in a sentence and up to 3 in a single word, in every voice;
      - 14 for digits, because numbers are spoken as words, up to 12.4 tokens a digit ("7777777777" is 124 tokens in English), so a piece holds 17 digits, not 62;
      - 40 for other symbols (up to 20 tokens) and for letters of other scripts, which the voice spells out (24 tokens in Thai, 27.5 in Tifinagh, 36 in Ethiopic);
      - 80 for emoji, which are read as their names (up to 62 tokens).
    - What the weights don't cover:
      - Lowercase Roman numerals with an "i" ("iii", "vii", "xiv", "xxi") cost 3 to 21 tokens with their space, 13 to 21 in English and Hindi, against a weight of 3 to 6, so a piece that is mostly such numerals can pass 509 tokens. A numeral with no vowel ("xv", "xx", "xl", "mcm") or in capitals is already spelled out. A rule for the rest would also spell out "il", "di", "mi", "ci", "li" and "vi" (Italian and Spanish words) and "did", "mix", "dix" and "civil", which cost 3 to 8 tokens, so the gap is left open.
      - One `Character` is never split and only its first scalar counts, so a chain of emoji joined by zero-width joiners weighs 80 however long it is. Real emoji cost up to 62 tokens, and a family of four 49 in Hindi, but 20 people in a chain cost 120. A chain long enough to pass 509 tokens isn't covered.
    - Run through sherpa-onnx, no piece the splitter made from stress texts cost more than 291 tokens, except pieces of lone letters: 22 lone "ê" in a row cost 439 in French, which is 1.82 a unit of weight and the most measured. In the voices where they cost most, "ü" and "æ" cost 373, "ñ" 351, "œ" 307 and "é" 241. The texts were Latin run-ons, numbers, Hindi, emoji, symbols, another script, URLs, words that espeak-ng spells out ("zzz", "hmm shhh brrr", "w w w", initialisms, Roman numerals and capitals), and 102 lone letters with a period.
  - **Clock times are misread.** sherpa-onnx turns every `:` into `,` before it phonemizes, so "7:45" is "siete coma cuarenta y cinco" in Spanish, "sette virgola quarantacinque" in Italian and "sept virgule quarante-cinq" in French. English and Hindi are fine. A French "7h45" or "7 h 45" says the letter "h" ("ash"), and an Italian "7.45" says "punto". `SherpaKokoroVoice.spokenText(_:language:)` rewrites the text before it's weighed and spoken, and the transcript keeps the original: a `:` between digits becomes a space, a French "h" after an hour becomes "heures" ("heure" for 0 and 1), and an Italian hour of 0 to 23 and minutes of 00 to 59 joined by `.` become two numbers. Other dots, Spanish and French ones too, are left alone.
  - **Short-lived C strings.** sherpa's Swift config holds C string pointers that last only until the autorelease pool drains. So the config is built and the engine created inside one `autoreleasepool`.
  - **Language codes:** the engine is created with `lang: "en-us"` (leaving it empty kills the process). Each call passes `extra["lang"]` and a speaker id. Don't use `"en"`, which means British English, or `"fr-fr"`, which produces no audio.
  - **Synthesis blocks.** It's synchronous, about a second per sentence on the Mac, so it runs on its own serial queue, never on the pipeline actor.

## File map

```
real-time-translator-ios/
  TranslatorEngines/
    Package.swift                                       (Tasks 1, 2, 3)
    Sources/KokoroEngine/SherpaKokoroVoice.swift          Kokoro on sherpa-onnx         (Task 1)
    Tests/KokoroEngineTests/SherpaKokoroVoiceTests.swift  file checks; real voice     (Task 1)
    Tests/EngineIntegrationTests/TranslateAndSpeakTests.swift  audio in, audio out   (Task 2)
    Sources/FixtureEval/Evaluation.swift                  waitForSpeech + timing         (Task 3)
    Sources/FixtureEval/Report.swift                      speech fields and columns      (Task 3)
    Sources/EngineEval/Options.swift                      --kokoro                       (Task 3)
    Sources/EngineEval/EngineEval.swift                   picks the voice                (Task 3)
    Tests/FixtureEvalTests/FixtureEvalTests.swift                                       (Task 3)
    Tests/EngineEvalTests/EngineEvalTests.swift                                         (Task 3)
```

---

### Task 1: SherpaKokoroVoice

**Files:**
- Modify: `TranslatorEngines/Package.swift` (replace the whole file)
- Create: `TranslatorEngines/Sources/KokoroEngine/SherpaKokoroVoice.swift`
- Test: `TranslatorEngines/Tests/KokoroEngineTests/SherpaKokoroVoiceTests.swift`

- [ ] **Step 1: Replace the package manifest**

```swift
// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "TranslatorEngines",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "GemmaEngine", targets: ["GemmaEngine"]),
        .library(name: "KokoroEngine", targets: ["KokoroEngine"]),
        .library(name: "FixtureEval", targets: ["FixtureEval"]),
        .library(name: "ModelStore", targets: ["ModelStore"]),
        .executable(name: "engine-eval", targets: ["EngineEval"]),
    ],
    dependencies: [
        .package(path: "../TranslatorCore"),
        .package(url: "https://github.com/google-ai-edge/LiteRT-LM", exact: "0.18.0"),
        .package(url: "https://github.com/k2-fsa/sherpa-onnx", exact: "1.13.8"),
    ],
    targets: [
        .target(name: "GemmaEngine", dependencies: [
            "TranslatorCore",
            .product(name: "LiteRTLM", package: "LiteRT-LM"),
        ]),
        .target(name: "KokoroEngine", dependencies: [
            "TranslatorCore",
            "ModelStore",
            .product(name: "sherpa-onnx", package: "sherpa-onnx"),
        ]),
        .target(name: "FixtureEval", dependencies: ["TranslatorCore"]),
        .target(name: "ModelStore"),
        .executableTarget(name: "EngineEval", dependencies: ["FixtureEval", "GemmaEngine", "TranslatorCore"]),
        .testTarget(name: "GemmaEngineTests", dependencies: [
            "GemmaEngine",
            "TranslatorCore",
            .product(name: "LiteRTLM", package: "LiteRT-LM"),
        ]),
        .testTarget(name: "FixtureEvalTests", dependencies: ["FixtureEval", "TranslatorCore"]),
        .testTarget(name: "EngineEvalTests", dependencies: ["EngineEval"]),
        .testTarget(name: "ModelStoreTests", dependencies: ["ModelStore"]),
        .testTarget(name: "KokoroEngineTests", dependencies: ["KokoroEngine", "ModelStore", "TranslatorCore"]),
    ]
)
```

- [ ] **Step 2: Write the failing tests**

```swift
import Foundation
import ModelStore
import Testing
import TranslatorCore
@testable import KokoroEngine

@Suite struct KokoroFileCheckTests {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("KokoroFileCheckTests-\(UUID().uuidString)")

    init() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    /// A sparse file of the given size, so the real sizes cost no disk space.
    func makeFile(_ name: String, size: Int64) throws {
        let url = directory.appendingPathComponent(name)
        FileManager.default.createFile(atPath: url.path, contents: nil)
        let handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: UInt64(size))
        try handle.close()
    }

    @Test func voicesMatchTheWebApp() {
        let voices = SherpaKokoroVoice.voices
        #expect(voices.count == Language.allCases.count)
        #expect(voices[.english] == .init(language: "en-us", speaker: 3))
        #expect(voices[.spanish] == .init(language: "es", speaker: 28))
        #expect(voices[.french] == .init(language: "fr", speaker: 30))
        #expect(voices[.hindi] == .init(language: "hi", speaker: 31))
        #expect(voices[.italian] == .init(language: "it", speaker: 35))
    }

    @Test func aMissingModelFileIsAnErrorNotACrash() {
        #expect(throws: KokoroError.missingFile("model.onnx")) {
            try SherpaKokoroVoice(modelDirectory: directory, espeakData: directory)
        }
    }

    @Test func aTruncatedModelFileIsRejected() throws {
        try makeFile("model.onnx", size: 1_000)
        #expect(throws: KokoroError.wrongSize("model.onnx", expected: 325_560_556, actual: 1_000)) {
            try SherpaKokoroVoice(modelDirectory: directory, espeakData: directory)
        }
    }

    @Test func missingEspeakDataIsAnError() throws {
        for file in ModelCatalog.kokoro.files {
            try makeFile(file.name, size: file.size)
        }
        #expect(throws: KokoroError.missingFile("espeak-ng-data/phontab")) {
            try SherpaKokoroVoice(modelDirectory: directory, espeakData: directory.appendingPathComponent("espeak-ng-data"))
        }
    }
}

/// Real Kokoro. These run only when KOKORO_DIR holds model.onnx, voices.bin,
/// tokens.txt and espeak-ng-data/, the layout `scripts/fetch-kokoro.sh <dir>` makes:
///
///     KOKORO_DIR=~/models/kokoro scripts/test-engines.sh
@Suite(.serialized, .enabled(if: RealKokoro.directory != nil, "set KOKORO_DIR to the Kokoro files"))
struct SherpaKokoroVoiceTests {
    @Test func speaksEveryLanguage() async throws {
        let voice = try RealKokoro.load()
        let sentences: [(Language, String)] = [
            (.english, "Can you help me find my hotel?"),
            (.spanish, "¿Me puedes ayudar a encontrar mi hotel?"),
            (.french, "Pouvez-vous m'aider à trouver mon hôtel ?"),
            (.hindi, "क्या आप मेरा होटल ढूँढने में मेरी मदद कर सकते हैं?"),
            (.italian, "Mi può aiutare a trovare il mio hotel?"),
        ]
        for (language, text) in sentences {
            let audio = try await voice.synthesize(text, language: language)
            #expect(audio.sampleRate == 24_000)
            #expect(audio.durationSeconds > 0.5 && audio.durationSeconds < 10, "\(language): \(audio.durationSeconds) s")
        }
    }

    @Test func callsAtTheSameTimeBothFinish() async throws {
        let voice = try RealKokoro.load()
        async let english = voice.synthesize("Hello there.", language: .english)
        async let spanish = voice.synthesize("Hola, ¿qué tal?", language: .spanish)
        let (first, second) = try await (english, spanish)
        #expect(!first.samples.isEmpty)
        #expect(!second.samples.isEmpty)
    }
}

enum RealKokoro {
    static let directory: URL? = ProcessInfo.processInfo.environment["KOKORO_DIR"]
        .map { URL(fileURLWithPath: NSString(string: $0).expandingTildeInPath) }

    static func load() throws -> SherpaKokoroVoice {
        let directory = try #require(directory)
        return try SherpaKokoroVoice(modelDirectory: directory, espeakData: directory.appendingPathComponent("espeak-ng-data"))
    }
}
```

- [ ] **Step 3: Run them and confirm they fail**

Run: `scripts/test-engines.sh --filter KokoroFileCheckTests`
Expected:
- The first run resolves sherpa-onnx 1.13.8 and onnxruntime-libs 1.28.2 and downloads their prebuilt xcframeworks, which takes a minute or two.
- The build then fails, because the `KokoroEngine` target has no sources yet.

- [ ] **Step 4: Implement**

```swift
import Foundation
import ModelStore
import SherpaOnnx
import TranslatorCore

public enum KokoroError: Error, Equatable {
    /// A model file, or the espeak-ng data, isn't where it should be.
    case missingFile(String)
    /// A model file isn't the pinned size, so it's incomplete or wrong.
    case wrongSize(String, expected: Int64, actual: Int64)
    /// sherpa-onnx couldn't create the engine.
    case engineFailed
    /// Synthesis produced no audio.
    case noAudio
}

/// Kokoro (kokoro-multi-lang-v1_0, fp32) through sherpa-onnx 1.13.8, as the
/// pipeline's `SpeechSynthesizer`.
///
/// - **Files are checked first.** sherpa-onnx ends the process on a missing or
///   corrupt model file instead of returning an error, so `init` checks every file
///   before creating the engine.
/// - **One engine for all languages.** The engine is created with `lang: "en-us"`.
///   Each call picks its espeak-ng language and Kokoro speaker through `extra["lang"]`
///   and `sid`.
/// - **Synthesis runs on its own serial queue.** It's synchronous and takes about a
///   second per sentence, so it stays off the caller's executor, one sentence at a time.
public final class SherpaKokoroVoice: SpeechSynthesizer, @unchecked Sendable {
    public struct Voice: Sendable, Equatable {
        /// espeak-ng language. "en" would mean British English, and "fr-fr" gives no audio.
        public let language: String
        public let speaker: Int
    }

    /// The web app's voices: af_heart, ef_dora, ff_siwis, hf_alpha, if_sara.
    public static let voices: [Language: Voice] = [
        .english: Voice(language: "en-us", speaker: 3),
        .spanish: Voice(language: "es", speaker: 28),
        .french: Voice(language: "fr", speaker: 30),
        .hindi: Voice(language: "hi", speaker: 31),
        .italian: Voice(language: "it", speaker: 35),
    ]

    /// Files espeak-ng can't start without.
    static let requiredEspeakFiles = ["phontab", "phonindex", "phondata", "intonations"]

    private let tts: SherpaOnnxOfflineTtsWrapper
    private let queue = DispatchQueue(label: "SherpaKokoroVoice", qos: .userInitiated)

    /// - Parameters:
    ///   - modelDirectory: holds `ModelCatalog.kokoro`'s files (model.onnx, voices.bin, tokens.txt).
    ///   - espeakData: the espeak-ng-data folder, bundled with the app.
    public init(modelDirectory: URL, espeakData: URL, threads: Int = 2) throws {
        for file in ModelCatalog.kokoro.files {
            let path = modelDirectory.appendingPathComponent(file.name).path
            guard let size = (try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? NSNumber else {
                throw KokoroError.missingFile(file.name)
            }
            guard size.int64Value == file.size else {
                throw KokoroError.wrongSize(file.name, expected: file.size, actual: size.int64Value)
            }
        }
        for name in Self.requiredEspeakFiles
        where !FileManager.default.fileExists(atPath: espeakData.appendingPathComponent(name).path) {
            throw KokoroError.missingFile("espeak-ng-data/\(name)")
        }

        // sherpa's config holds C string pointers that live only until the
        // autorelease pool drains, so the engine is created inside the same pool.
        let tts = autoreleasepool {
            let kokoro = sherpaOnnxOfflineTtsKokoroModelConfig(
                model: modelDirectory.appendingPathComponent("model.onnx").path,
                voices: modelDirectory.appendingPathComponent("voices.bin").path,
                tokens: modelDirectory.appendingPathComponent("tokens.txt").path,
                dataDir: espeakData.path,
                lang: "en-us"
            )
            var config = sherpaOnnxOfflineTtsConfig(
                model: sherpaOnnxOfflineTtsModelConfig(kokoro: kokoro, numThreads: threads, debug: 0, provider: "cpu")
            )
            return SherpaOnnxOfflineTtsWrapper(config: &config)
        }
        guard tts.tts != nil else { throw KokoroError.engineFailed }
        self.tts = tts
    }

    public func synthesize(_ text: String, language: Language) async throws -> SynthesizedAudio {
        guard let voice = Self.voices[language] else { throw KokoroError.noAudio }
        return try await withCheckedThrowingContinuation { continuation in
            queue.async { [self] in
                let generated = autoreleasepool {
                    tts.generateWithConfig(
                        text: text,
                        config: SherpaOnnxGenerationConfigSwift(speed: 1.0, sid: voice.speaker, extra: ["lang": voice.language]),
                        callback: nil,
                        arg: nil
                    )
                }
                guard generated.audio != nil, generated.n > 0 else {
                    continuation.resume(throwing: KokoroError.noAudio)
                    return
                }
                continuation.resume(returning: SynthesizedAudio(samples: generated.samples, sampleRate: Int(generated.sampleRate)))
            }
        }
    }
}
```

- [ ] **Step 5: Run the tests without the model**

Run: `scripts/test-engines.sh`
Expected:
- 4 `KokoroFileCheckTests` pass.
- `SherpaKokoroVoiceTests` is skipped with "set KOKORO_DIR to the Kokoro files".
- Everything else passes as before.

- [ ] **Step 6: Run the tests with the model**

Run: `KOKORO_DIR=<kokoro dir> scripts/test-engines.sh --filter SherpaKokoroVoiceTests`
Expected: 2 tests pass in about 10 s.

If you have no Kokoro folder yet, `scripts/fetch-kokoro.sh <dir>` makes one; it downloads about 370 MB.

- [ ] **Step 7: Commit**

```bash
git add TranslatorEngines
git commit -m "Add the Kokoro voice on sherpa-onnx"
```

---

### Task 2: The whole flow in one process

This one test plays fixture en-05 ("Can you help me find my hotel?") into the real pipeline. Gemma translates it to Spanish, and Kokoro speaks the translation. It also proves that LiteRT-LM and sherpa-onnx can share a process, which the app needs.

**Files:**
- Modify: `TranslatorEngines/Package.swift` (replace the whole file)
- Test: `TranslatorEngines/Tests/EngineIntegrationTests/TranslateAndSpeakTests.swift`

- [ ] **Step 1: Replace the package manifest**

```swift
// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "TranslatorEngines",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "GemmaEngine", targets: ["GemmaEngine"]),
        .library(name: "KokoroEngine", targets: ["KokoroEngine"]),
        .library(name: "FixtureEval", targets: ["FixtureEval"]),
        .library(name: "ModelStore", targets: ["ModelStore"]),
        .executable(name: "engine-eval", targets: ["EngineEval"]),
    ],
    dependencies: [
        .package(path: "../TranslatorCore"),
        .package(url: "https://github.com/google-ai-edge/LiteRT-LM", exact: "0.18.0"),
        .package(url: "https://github.com/k2-fsa/sherpa-onnx", exact: "1.13.8"),
    ],
    targets: [
        .target(name: "GemmaEngine", dependencies: [
            "TranslatorCore",
            .product(name: "LiteRTLM", package: "LiteRT-LM"),
        ]),
        .target(name: "KokoroEngine", dependencies: [
            "TranslatorCore",
            "ModelStore",
            .product(name: "sherpa-onnx", package: "sherpa-onnx"),
        ]),
        .target(name: "FixtureEval", dependencies: ["TranslatorCore"]),
        .target(name: "ModelStore"),
        .executableTarget(name: "EngineEval", dependencies: ["FixtureEval", "GemmaEngine", "TranslatorCore"]),
        .testTarget(name: "GemmaEngineTests", dependencies: [
            "GemmaEngine",
            "TranslatorCore",
            .product(name: "LiteRTLM", package: "LiteRT-LM"),
        ]),
        .testTarget(name: "FixtureEvalTests", dependencies: ["FixtureEval", "TranslatorCore"]),
        .testTarget(name: "EngineEvalTests", dependencies: ["EngineEval"]),
        .testTarget(name: "ModelStoreTests", dependencies: ["ModelStore"]),
        .testTarget(name: "KokoroEngineTests", dependencies: ["KokoroEngine", "ModelStore", "TranslatorCore"]),
        .testTarget(name: "EngineIntegrationTests", dependencies: ["GemmaEngine", "KokoroEngine", "TranslatorCore"]),
    ]
)
```

- [ ] **Step 2: Write the test**

```swift
import Foundation
import Testing
import TranslatorCore
@testable import GemmaEngine
@testable import KokoroEngine

/// The whole phone flow on the Mac: a recorded phrase goes through the real
/// pipeline, Gemma translates it and Kokoro speaks the translation. It also proves
/// that LiteRT-LM and sherpa-onnx (with onnxruntime) can live in one process.
///
///     GEMMA_MODEL=~/models/gemma-4-E2B-it.litertlm KOKORO_DIR=~/models/kokoro scripts/test-engines.sh
@Suite(
    .serialized,
    .timeLimit(.minutes(1)),
    .enabled(
        if: ProcessInfo.processInfo.environment["GEMMA_MODEL"] != nil
            && ProcessInfo.processInfo.environment["KOKORO_DIR"] != nil,
        "set GEMMA_MODEL and KOKORO_DIR"
    )
)
struct TranslateAndSpeakTests {
    @Test func aSpokenEnglishPhraseComesOutAsSpokenSpanish() async throws {
        let environment = ProcessInfo.processInfo.environment
        var settings = LiteRTGemmaModel.Settings()
        settings.backend = .cpu
        let model = try await LiteRTGemmaModel.load(
            modelURL: URL(fileURLWithPath: NSString(string: environment["GEMMA_MODEL"]!).expandingTildeInPath),
            cacheDirectory: FileManager.default.temporaryDirectory.appendingPathComponent("litert-cache"),
            settings: settings
        )
        let kokoro = URL(fileURLWithPath: NSString(string: environment["KOKORO_DIR"]!).expandingTildeInPath)
        let voice = try SherpaKokoroVoice(modelDirectory: kokoro, espeakData: kokoro.appendingPathComponent("espeak-ng-data"))

        // Fixture en-05: "Can you help me find my hotel?"
        let fixture = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()  // EngineIntegrationTests
            .deletingLastPathComponent()  // Tests
            .deletingLastPathComponent()  // TranslatorEngines
            .deletingLastPathComponent()  // repo root
            .appendingPathComponent("Fixtures/wav/en-05.wav")
        let audio = try WAVDecoder.decode(Data(contentsOf: fixture))
        var configuration = TranslationPipeline.Configuration(direction: Direction(source: .english, target: .spanish))
        configuration.inputSampleRate = audio.sampleRate
        let pipeline = TranslationPipeline(model: model, voice: voice, configuration: configuration)

        await pipeline.submit(audio.samples)
        var transcript: TranscriptEntry?
        var speech: [SpeechChunk] = []
        events: for await event in pipeline.events {
            switch event {
            case .transcript(let entry):
                transcript = entry
            case .speech(let chunk):
                speech.append(chunk)
            case .speechDone:
                break events
            case .noSpeech, .unintelligible, .modelError, .fatal:
                Issue.record("unexpected \(event)")
                break events
            default:
                continue
            }
        }
        await pipeline.stop()

        let entry = try #require(transcript)
        #expect(entry.source.lowercased().contains("hotel"))
        #expect(entry.target.lowercased().contains("hotel"))
        #expect(!speech.isEmpty)
        #expect(speech.allSatisfy { $0.audio.sampleRate == 24_000 && $0.audio.durationSeconds > 0.3 })
    }
}
```

- [ ] **Step 3: Run it**

Run: `scripts/test-engines.sh --filter TranslateAndSpeakTests`
Expected: the test is skipped with "set GEMMA_MODEL and KOKORO_DIR". The build proves the two engines link together.

Run: `GEMMA_MODEL=<path to gemma-4-E2B-it.litertlm> KOKORO_DIR=<kokoro dir> scripts/test-engines.sh --filter TranslateAndSpeakTests`
Expected: 1 test passes in about 5–10 s.

- [ ] **Step 4: Commit**

```bash
git add TranslatorEngines
git commit -m "Test the whole flow: spoken phrase in, spoken translation out"
```

---

### Task 3: Speech timing in FixtureEval and engine-eval

What changes:
- `evaluate(..., waitForSpeech:)` can now wait for the voice to finish. It records the time from submit to the first spoken sentence, the synthesis time per sentence, the audio length, and how many sentences were skipped.
- When any result has speech timing, the summary adds two columns: "first audio" (median) and "speech RTF" (synthesis time over audio length; under 1 means faster than speech).
- `engine-eval --kokoro <dir>` speaks with the real voice. Without it, nothing changes.

The app's Diagnostics screen will use exactly these numbers.

**Files:**
- Modify: `TranslatorEngines/Package.swift` (replace the whole file: `EngineEval` now depends on `KokoroEngine`)
- Modify, replacing each whole file:
  - `TranslatorEngines/Sources/FixtureEval/Evaluation.swift`
  - `TranslatorEngines/Sources/FixtureEval/Report.swift`
  - `TranslatorEngines/Sources/EngineEval/Options.swift`
  - `TranslatorEngines/Sources/EngineEval/EngineEval.swift`
- Test, replacing each whole file:
  - `TranslatorEngines/Tests/FixtureEvalTests/FixtureEvalTests.swift`
  - `TranslatorEngines/Tests/EngineEvalTests/EngineEvalTests.swift`

- [ ] **Step 1: Replace the package manifest**

```swift
// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "TranslatorEngines",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "GemmaEngine", targets: ["GemmaEngine"]),
        .library(name: "KokoroEngine", targets: ["KokoroEngine"]),
        .library(name: "FixtureEval", targets: ["FixtureEval"]),
        .library(name: "ModelStore", targets: ["ModelStore"]),
        .executable(name: "engine-eval", targets: ["EngineEval"]),
    ],
    dependencies: [
        .package(path: "../TranslatorCore"),
        .package(url: "https://github.com/google-ai-edge/LiteRT-LM", exact: "0.18.0"),
        .package(url: "https://github.com/k2-fsa/sherpa-onnx", exact: "1.13.8"),
    ],
    targets: [
        .target(name: "GemmaEngine", dependencies: [
            "TranslatorCore",
            .product(name: "LiteRTLM", package: "LiteRT-LM"),
        ]),
        .target(name: "KokoroEngine", dependencies: [
            "TranslatorCore",
            "ModelStore",
            .product(name: "sherpa-onnx", package: "sherpa-onnx"),
        ]),
        .target(name: "FixtureEval", dependencies: ["TranslatorCore"]),
        .target(name: "ModelStore"),
        .executableTarget(name: "EngineEval", dependencies: ["FixtureEval", "GemmaEngine", "KokoroEngine", "TranslatorCore"]),
        .testTarget(name: "GemmaEngineTests", dependencies: [
            "GemmaEngine",
            "TranslatorCore",
            .product(name: "LiteRTLM", package: "LiteRT-LM"),
        ]),
        .testTarget(name: "FixtureEvalTests", dependencies: ["FixtureEval", "TranslatorCore"]),
        .testTarget(name: "EngineEvalTests", dependencies: ["EngineEval"]),
        .testTarget(name: "ModelStoreTests", dependencies: ["ModelStore"]),
        .testTarget(name: "KokoroEngineTests", dependencies: ["KokoroEngine", "ModelStore", "TranslatorCore"]),
        .testTarget(name: "EngineIntegrationTests", dependencies: ["GemmaEngine", "KokoroEngine", "TranslatorCore"]),
    ]
)
```

- [ ] **Step 2: Replace the tests**

`FixtureEvalTests.swift`:

```swift
import Foundation
import Testing
import TranslatorCore
@testable import FixtureEval

@Suite struct ScoringTests {
    @Test func textsThatDifferOnlyInCaseAndPunctuationMatch() {
        #expect(similarity("Can you help me find my hotel?", "can you help me, find my hotel") == 1)
    }

    @Test func similarityFallsWithEachEdit() {
        #expect(similarity("abcd", "abce") == 0.75)
        #expect(similarity("abc", "") == 0)
        #expect(similarity("", "") == 1)
    }

    @Test func normalizingKeepsTheColonInTimes() {
        #expect(normalized("The train leaves at 7:45.") == "the train leaves at 7:45")
        #expect(normalized("¿Cuánto   cuesta, $25?") == "cuánto cuesta 25")
    }

    @Test func aNumberCountsAsRightInDigitsOrInWords() {
        let time = ["7:45", "seven forty-five", "quarter to eight"]
        #expect(numbersRight(translation: "The train leaves at 7:45.", accepted: time) == true)
        #expect(numbersRight(translation: "The train leaves at seven forty five.", accepted: time) == true)
        #expect(numbersRight(translation: "It leaves at a quarter to eight", accepted: time) == true)
        #expect(numbersRight(translation: "The train leaves at seven fifteen.", accepted: time) == false)
    }

    @Test func numbersMatchWholeWordsOnly() {
        #expect(numbersRight(translation: "Cuesta 250 dólares.", accepted: ["25", "veinticinco"]) == false)
        #expect(numbersRight(translation: "Cuesta $25.", accepted: ["25", "veinticinco"]) == true)
    }

    @Test func aPhraseWithoutANumberIsNotScored() {
        #expect(numbersRight(translation: "Mucho gusto.", accepted: []) == nil)
    }
}

@Suite struct SummaryTests {
    @Test func tabulatesEachLanguageAndListsNumbersAndProblems() {
        var kept = FixtureResult(id: "en-08", language: "English", target: "Italian", said: "The train leaves at 7:45.", status: .ok)
        kept.heard = "The train leaves at 7:45"
        kept.translation = "Il treno parte alle 7:45."
        kept.similarity = 1
        kept.numbersRight = true
        kept.firstTokenSeconds = 0.5
        kept.modelSeconds = 1
        var refused = FixtureResult(id: "en-01", language: "English", target: "Spanish", said: "Nice to meet you.", status: .invalid)
        refused.heard = "Nice to meet you"
        refused.translation = "No puedo"
        refused.similarity = 0.5
        refused.firstTokenSeconds = 0.7
        refused.modelSeconds = 2
        var garbled = FixtureResult(id: "es-01", language: "Spanish", target: "English", said: "Mucho gusto.", status: .unintelligible)
        garbled.detail = "hmm"
        var changed = kept
        changed.run = 2
        changed.translation = "Il treno parte alle sette e quindici."
        changed.numbersRight = false

        let lines = summary(of: [kept, refused, garbled, changed])
        let english = lines[1]
        #expect(english.hasPrefix("English"))
        for cell in ["3/3", "2/3", "0.83", "1/2", "0.50 s", "1.00 s"] {
            #expect(english.contains(cell), "missing \(cell) in \(english)")
        }
        #expect(lines[2].hasPrefix("Spanish") && lines[2].contains("0/1"))
        #expect(lines[3].hasPrefix("All") && lines[3].contains("3/4") && lines[3].contains("2/4"))
        #expect(lines.contains { $0.hasPrefix("  en-08  1/2 right") })
        #expect(lines.contains { $0 == "      ✓ 1× \"Il treno parte alle 7:45.\"" })
        #expect(lines.contains { $0 == "      ✗ 1× \"Il treno parte alle sette e quindici.\"" })
        let problems = lines.drop { $0 != "Needs a look" }
        #expect(problems.contains { $0.contains("en-01") })
        #expect(problems.contains { $0.contains("es-01") })
        #expect(!problems.contains { $0.contains("en-08") })
    }
}

@Suite struct SpeechSummaryTests {
    @Test func speechColumnsAppearOnlyWhenAVoiceRan() {
        var spoken = FixtureResult(id: "en-01", language: "English", target: "Spanish", said: "Nice to meet you.", status: .ok)
        spoken.heard = "Nice to meet you"
        spoken.translation = "Mucho gusto."
        spoken.firstTokenSeconds = 0.5
        spoken.modelSeconds = 1
        spoken.firstAudioSeconds = 1.8
        spoken.synthesisSeconds = [0.4, 0.5]
        spoken.audioSeconds = 2
        let withSpeech = summary(of: [spoken])
        #expect(withSpeech[0].contains("first audio") && withSpeech[0].contains("speech RTF"))
        #expect(withSpeech[1].contains("1.80 s") && withSpeech[1].contains("0.45"))

        spoken.firstAudioSeconds = nil
        #expect(!summary(of: [spoken])[0].contains("first audio"))
    }
}

@Suite struct EvaluationTests {
    /// The repo's Fixtures, found from this file's location.
    static let fixtures = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()  // FixtureEvalTests
        .deletingLastPathComponent()  // Tests
        .deletingLastPathComponent()  // TranslatorEngines
        .deletingLastPathComponent()  // repo root
        .appendingPathComponent("Fixtures")

    func fixture(_ id: String) throws -> Fixture {
        try #require(Fixture.all(in: Self.fixtures).first { $0.id == id })
    }

    @Test func everyFixtureLoadsAndHasItsRecording() throws {
        let all = try Fixture.all(in: Self.fixtures)
        #expect(all.count == 50)
        #expect(all.filter { $0.numbers != nil }.count == 10)
        for fixture in all {
            #expect(try fixture.audio(in: Self.fixtures).sampleRate == 16_000)
        }
    }

    @Test func aValidAnswerIsScored() async throws {
        let model = CannedModel("English: The train leaves at 7:45\nItalian: Il treno parte alle 7:45.")
        let result = try await evaluate(try fixture("en-08"), in: Self.fixtures, model: model, voice: Mute(), preserveNumbers: true)
        #expect(result.status == .ok)
        #expect(result.heard == "The train leaves at 7:45")
        #expect(result.translation == "Il treno parte alle 7:45.")
        #expect(result.similarity == 1)
        #expect(result.numbersRight == true)
        #expect(result.modelSeconds != nil)
        #expect(model.systemPrompts.first?.contains("4. NUMBERS:") == true)
    }

    @Test func theSvcPromptLeavesTheNumbersDirectiveOut() async throws {
        let model = CannedModel("English: Nice to meet you\nSpanish: Mucho gusto.")
        _ = try await evaluate(try fixture("en-01"), in: Self.fixtures, model: model, voice: Mute(), preserveNumbers: false)
        #expect(model.systemPrompts.first?.contains("NUMBERS") == false)
    }

    @Test func aChangedNumberIsCaught() async throws {
        let model = CannedModel("English: The train leaves at 7:45\nItalian: Il treno parte alle sette e quindici.")
        let result = try await evaluate(try fixture("en-08"), in: Self.fixtures, model: model, voice: Mute(), preserveNumbers: true)
        #expect(result.status == .ok)
        #expect(result.numbersRight == false)
    }

    @Test func speechIsTimedWhenWaitingForIt() async throws {
        let model = CannedModel("English: The train leaves at 7:45\nItalian: Il treno parte. Alle 7:45.")
        let result = try await evaluate(
            try fixture("en-08"), in: Self.fixtures, model: model, voice: OneSecondVoice(), preserveNumbers: true, waitForSpeech: true
        )
        #expect(result.status == .ok)
        #expect(result.synthesisSeconds?.count == 2)  // two sentences
        #expect(result.audioSeconds == 2)
        #expect(result.skippedSentences == nil)
        let firstAudio = try #require(result.firstAudioSeconds)
        #expect(firstAudio >= (result.modelSeconds ?? 0))
    }

    @Test func aSentenceTheVoiceFailsOnIsCounted() async throws {
        let model = CannedModel("English: Nice to meet you\nSpanish: Mucho gusto. Encantado.")
        let result = try await evaluate(
            try fixture("en-01"), in: Self.fixtures, model: model, voice: OneSecondVoice(failing: "Encantado."), preserveNumbers: true, waitForSpeech: true
        )
        #expect(result.synthesisSeconds?.count == 1)
        #expect(result.skippedSentences == 1)
    }

    @Test func withoutWaitingNoSpeechIsRecorded() async throws {
        let model = CannedModel("English: Nice to meet you\nSpanish: Mucho gusto.")
        let result = try await evaluate(try fixture("en-01"), in: Self.fixtures, model: model, voice: OneSecondVoice(), preserveNumbers: true)
        #expect(result.firstAudioSeconds == nil)
        #expect(result.synthesisSeconds == nil)
    }

    @Test func otherOutcomesAreRecorded() async throws {
        let silence = try await evaluate(try fixture("en-01"), in: Self.fixtures, model: CannedModel(""), voice: Mute(), preserveNumbers: true)
        #expect(silence.status == .noSpeech)
        let garbled = try await evaluate(try fixture("en-01"), in: Self.fixtures, model: CannedModel("just noise"), voice: Mute(), preserveNumbers: true)
        #expect(garbled.status == .unintelligible)
        #expect(garbled.detail == "just noise")
    }
}

/// Answers every phrase with the same text and records the system prompts it got.
private final class CannedModel: TranslationModel, @unchecked Sendable {
    private let answer: String
    private let lock = NSLock()
    private var prompts: [String] = []

    init(_ answer: String) {
        self.answer = answer
    }

    var systemPrompts: [String] { lock.withLock { prompts } }

    func translate(audioWAV: Data, systemPrompt: String, userPrompt: String) -> AsyncThrowingStream<String, Error> {
        lock.withLock { prompts.append(systemPrompt) }
        let answer = self.answer
        return AsyncThrowingStream { continuation in
            if !answer.isEmpty {
                continuation.yield(answer)
            }
            continuation.finish()
        }
    }
}

/// One second of silence per sentence, except for the sentence it fails on.
private struct OneSecondVoice: SpeechSynthesizer {
    struct Failure: Error {}
    var failing: String?

    func synthesize(_ text: String, language: Language) async throws -> SynthesizedAudio {
        if text == failing { throw Failure() }
        return SynthesizedAudio(samples: [Float](repeating: 0, count: 24_000), sampleRate: 24_000)
    }
}

private struct Mute: SpeechSynthesizer {
    func synthesize(_ text: String, language: Language) async throws -> SynthesizedAudio {
        SynthesizedAudio(samples: [], sampleRate: 24_000)
    }
}
```

`EngineEvalTests.swift`:

```swift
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
```

- [ ] **Step 3: Run them and confirm they fail**

Run: `scripts/test-engines.sh --filter "FixtureEvalTests|EngineEvalTests"`
Expected: compile errors such as `extra argument 'waitForSpeech' in call`, `value of type 'FixtureResult' has no member 'firstAudioSeconds'` and `value of type 'Options' has no member 'kokoro'`.

- [ ] **Step 4: Replace `Evaluation.swift`**

```swift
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
```

- [ ] **Step 5: Replace `Report.swift`**

```swift
import Foundation

/// One fixture's outcome, as printed and as written to JSON.
public struct FixtureResult: Codable, Equatable, Sendable {
    public enum Status: String, Codable, Sendable {
        case ok
        case invalid
        case noSpeech = "no-speech"
        case unintelligible
        case modelError = "model-error"
    }

    public let id: String
    public let language: String
    public let target: String
    public let said: String
    public let status: Status
    /// Which of the --repeat runs this was, from 1.
    public var run = 1
    public var heard: String?
    public var translation: String?
    public var similarity: Double?
    /// Nil when the fixture has no number.
    public var numbersRight: Bool?
    public var firstTokenSeconds: Double?
    public var modelSeconds: Double?
    /// From submitting the phrase to its first spoken sentence. Only when a voice ran.
    public var firstAudioSeconds: Double?
    /// Synthesis time of each spoken sentence, in order.
    public var synthesisSeconds: [Double]?
    /// Total length of the spoken audio.
    public var audioSeconds: Double?
    /// Sentences the voice failed on.
    public var skippedSentences: Int?
    /// The unparsed answer, or the model's error message.
    public var detail: String?

    public init(_ fixture: Fixture, status: Status) {
        self.init(id: fixture.id, language: fixture.language, target: fixture.target, said: fixture.text, status: status)
    }

    init(id: String, language: String, target: String, said: String, status: Status) {
        self.id = id
        self.language = language
        self.target = target
        self.said = said
        self.status = status
    }

    public var hasTranscript: Bool { status == .ok || status == .invalid }

    /// The progress line printed as each fixture finishes.
    public var line: String {
        let time = modelSeconds.map { String(format: "%5.2f s", $0) } ?? "       "
        let outcome = hasTranscript
            ? "\"\(heard ?? "")\" → \"\(translation ?? "")\""
            : detail.map { "\($0.debugDescription)" } ?? ""
        return "\(id)  \(left(status.rawValue, 14))  \(time)  \(outcome)"
    }
}

/// The run's settings and results, written by --out.
public struct RunRecord: Codable, Sendable {
    public let model: String
    public let backend: String
    public let activation: String
    public let prompt: String
    public let order: String
    public let seed: Int32?
    public let voice: String
    public let loadSeconds: Double
    public let results: [FixtureResult]

    public init(
        model: String,
        backend: String,
        activation: String,
        prompt: String,
        order: String,
        seed: Int32?,
        voice: String,
        loadSeconds: Double,
        results: [FixtureResult]
    ) {
        self.model = model
        self.backend = backend
        self.activation = activation
        self.prompt = prompt
        self.order = order
        self.seed = seed
        self.voice = voice
        self.loadSeconds = loadSeconds
        self.results = results
    }
}

/// The end-of-run report: a per-language table, every number phrase, and anything
/// that didn't come back as a valid translation.
public func summary(of results: [FixtureResult]) -> [String] {
    var languages: [String] = []
    for result in results where !languages.contains(result.language) {
        languages.append(result.language)
    }
    let withSpeech = results.contains { $0.firstAudioSeconds != nil }
    var header = "\(left("language", 9))  \(right("parsed", 6))  \(right("valid", 6))  \(right("similarity", 10))  "
        + "\(right("numbers", 7))  \(right("first token", 11))  \(right("total", 7))"
    if withSpeech {
        header += "  \(right("first audio", 11))  \(right("speech RTF", 10))"
    }
    var lines = [header]
    for language in languages {
        lines.append(row(language, results.filter { $0.language == language }, withSpeech: withSpeech))
    }
    lines.append(row("All", results, withSpeech: withSpeech))

    let numberPhrases = results.filter { $0.numbersRight != nil }
    if !numberPhrases.isEmpty {
        lines.append("")
        lines.append("Number phrases (✓ number right, ✗ number changed)")
        var ids: [String] = []
        for result in numberPhrases where !ids.contains(result.id) {
            ids.append(result.id)
        }
        for id in ids {
            let runs = numberPhrases.filter { $0.id == id }
            let right = runs.filter { $0.numbersRight == true }.count
            lines.append("  \(id)  \(right)/\(runs.count) right  \"\(runs[0].said)\" → \(runs[0].target)")
            var answers: [(text: String, isRight: Bool, count: Int)] = []
            for run in runs {
                let text = run.translation ?? "(\(run.status.rawValue))"
                if let index = answers.firstIndex(where: { $0.text == text }) {
                    answers[index].count += 1
                } else {
                    answers.append((text, run.numbersRight == true, 1))
                }
            }
            for answer in answers {
                lines.append("      \(answer.isRight ? "✓" : "✗") \(answer.count)× \"\(answer.text)\"")
            }
        }
    }

    let problems = results.filter { $0.status != .ok }
    if !problems.isEmpty {
        lines.append("")
        lines.append("Needs a look")
        lines.append(contentsOf: problems.map { "  \($0.line)" })
    }
    return lines
}

private func row(_ name: String, _ results: [FixtureResult], withSpeech: Bool) -> String {
    let transcribed = results.filter(\.hasTranscript)
    let similarities = transcribed.compactMap(\.similarity)
    let numbers = results.compactMap(\.numbersRight)
    let meanSimilarity = similarities.isEmpty ? "-" : String(format: "%.2f", similarities.reduce(0, +) / Double(similarities.count))
    let numbersCell = numbers.isEmpty ? "-" : "\(numbers.filter { $0 }.count)/\(numbers.count)"
    var line = "\(left(name, 9))  \(right("\(transcribed.count)/\(results.count)", 6))  "
        + "\(right("\(results.filter { $0.status == .ok }.count)/\(results.count)", 6))  "
        + "\(right(meanSimilarity, 10))  \(right(numbersCell, 7))  "
        + "\(right(seconds(median(results.compactMap(\.firstTokenSeconds))), 11))  "
        + "\(right(seconds(median(results.compactMap(\.modelSeconds))), 7))"
    if withSpeech {
        // Real-time factor: synthesis time over audio length. Under 1 is faster than speech.
        let synthesis = results.compactMap(\.synthesisSeconds).joined().reduce(0, +)
        let audio = results.compactMap(\.audioSeconds).reduce(0, +)
        let rtf = audio > 0 ? String(format: "%.2f", synthesis / audio) : "-"
        line += "  \(right(seconds(median(results.compactMap(\.firstAudioSeconds))), 11))  \(right(rtf, 10))"
    }
    return line
}

func median(_ values: [Double]) -> Double? {
    guard !values.isEmpty else { return nil }
    let sorted = values.sorted()
    let middle = sorted.count / 2
    return sorted.count.isMultiple(of: 2) ? (sorted[middle - 1] + sorted[middle]) / 2 : sorted[middle]
}

private func seconds(_ value: Double?) -> String {
    value.map { String(format: "%.2f s", $0) } ?? "-"
}

private func left(_ text: String, _ width: Int) -> String {
    text + String(repeating: " ", count: max(0, width - text.count))
}

private func right(_ text: String, _ width: Int) -> String {
    String(repeating: " ", count: max(0, width - text.count)) + text
}
```

- [ ] **Step 6: Replace `Options.swift`**

```swift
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
```

- [ ] **Step 7: Replace `EngineEval.swift`**

```swift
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
```

- [ ] **Step 8: Run the tests**

Run: `scripts/test-engines.sh`
Expected: 54 tests. 46 pass, and 8 are skipped:
- 3 that need Gemma;
- 2 live Hugging Face tests;
- 2 that need Kokoro;
- 1 that needs both.

- [ ] **Step 9: Try the eval with the voice**

Run: `scripts/eval-gemma.sh --model <path to gemma-4-E2B-it.litertlm> --kokoro <kokoro dir> --only en-01,en-05,es-02,hi-05,fr-04,it-10`
Expected:
- Six `ok` lines.
- The summary includes "first audio" and "speech RTF" columns. On an M2 Max CPU, first audio is about 2–2.7 s and the speech RTF is about 0.45–0.6.

- [ ] **Step 10: Commit**

```bash
git add TranslatorEngines
git commit -m "Time speech in the fixture eval; engine-eval --kokoro"
```

---

## Done when

- `scripts/test-engines.sh` passes 46 tests and skips 8.
- With `GEMMA_MODEL` and `KOKORO_DIR` set, the Gemma, Kokoro and translate-and-speak tests pass too.
- `engine-eval --kokoro` reports first-audio time and speech RTF.
- There is no remote, and the commit messages have no attribution lines.
