# Gemma Engine on the Mac Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Run Gemma 4 through the app's own code on the Mac. That means the LiteRT-LM adapter (`LiteRTGemmaModel`) and an `engine-eval` tool that sends the audio fixtures through the real `TranslationPipeline`. Translation quality, numbers and cancellation are then settled before the phone is involved.

**Architecture:**
- **TranslatorEngines**, a second SwiftPM package next to TranslatorCore, for iOS 17 and macOS 14. It contains:
  - `GemmaEngine`, a library with `LiteRTGemmaModel`. It conforms to TranslatorCore's `TranslationModel`.
  - `FixtureEval`, a library that runs one audio fixture through a `TranslationPipeline` and scores the result. The app's Diagnostics screen will reuse it, so Mac and phone numbers can be compared directly.
  - `EngineEval`, a macOS command-line tool (`engine-eval`) built on `FixtureEval`.
- **Running it:** LiteRT-LM ships a macOS slice, so the adapter builds and runs on the Mac with only the Command Line Tools installed.
- **Kokoro (sherpa-onnx)** gets its own target in `docs/superpowers/plans/2026-10-19-kokoro-engine-mac.md`. sherpa-onnx's Swift package ships a macOS slice too, so the voice is also tested on the Mac.

**Tech Stack:**
- Swift 6.4 (Swift 6 language mode) and Swift Testing.
- LiteRT-LM 0.18.0 (`LiteRTLM`, pinned exactly).
- Gemma 4 E2B and E4B `.litertlm` files.

**Spec:** `docs/superpowers/specs/2026-10-18-ios-on-device-translator-design.md`, sections 3, 9 and 13. **Background:** `docs/phase0-mac-results.md`.

**Prerequisite:** all of `docs/superpowers/plans/2026-10-18-translator-core.md` (Tasks 1–10). This plan needs its `Protocols.swift` (`TranslationModel`, `SpeechSynthesizer`), `TranslationPipeline`, `WAVEncoder` and `PromptBuilder(preserveNumbers:)`.

**Status:** Done. All 8 tasks have landed (Task 2 on the core branch; Task 8 commits nothing), and review follow-ups changed their code afterwards:
- 499d491 and f00fd59, where `WAVDecoder` rejects unusable sample rates and tests pin its edge cases;
- 8591507, 923bd29 and 53cd9ba, where `ConversationLease` waits even in a cancelled task, frees the conversation outside its lock, and sends a cancel again when LiteRT-LM loses one (`LiteRTGemmaModel` calls it on every chunk);
- eef5191 (from the Kokoro plan), 0024cb7, cb3d380, 9207948, d139f29, d7d8b0c, a4d5513 and 35ce8b5, where `evaluate` times out, reports only outcomes it saw, scores numbers apart from words and times speech;
- 14253c5 and de916e5, where `engine-eval` checks its inputs before loading, warms up, and times the voice's start-up apart from the model's.

The repo, not the code blocks below, is the reference for every file. Don't re-run a task: its "Create" steps would undo those follow-ups. The test counts under "Done when" are the plan's; the suites have grown since.

---

## Ground rules

- **Repo:** `/Users/akhasgiwala/Personal/Projects/translator/real-time-translator-ios`. It is a local git repo with **no remote**. Never add a remote and never push.
- **Commits:** plain messages, with no AI-attribution lines or trailers.
- **Running tests:** use `scripts/test-core.sh` and `scripts/test-engines.sh`. Task 3 turns these into wrappers around `scripts/swift-test.sh`.
  - Without Xcode, SwiftPM's default build system fails to start, and Swift Testing isn't on the default search paths. The scripts add the right flags.
  - Extra arguments go to `swift test`.
- **Model files are never committed** (`*.litertlm` is git-ignored).
  - Tests that need Gemma read its path from `GEMMA_MODEL` and are skipped when it isn't set.
  - Files are `gemma-4-E2B-it.litertlm` (2,588,147,712 bytes) and `gemma-4-E4B-it.litertlm` (3,659,530,240 bytes) from `litert-community` on Hugging Face. The spec's section 7 has the revisions and SHA-256s.
- **LiteRT-LM traps this design works around.** Both were found on the real model, and both are covered by tests in Task 5:
  - **The 10-minute stall:**
    - `sendMessageStream`'s final callback releases a reference to the `Conversation`.
    - If that is the last reference, the conversation is destroyed on LiteRT-LM's callback thread. Its destructor waits for that same thread, which stalls the whole engine for 10 minutes. The log shows `DEADLINE_EXCEEDED ... callback_thread_pool`.
    - `ConversationLease` (Task 4) prevents this.
  - **Cancel semantics:**
    - Cancelling the task that reads `sendMessageStream` only ends the Swift stream; generation keeps going. Only `Conversation.cancel()` stops it.
    - A cancel sent before the message is queued finds nothing to stop.

## File map

```
real-time-translator-ios/
  Fixtures/fixtures.json                 + accepted renderings of each number phrase      (Task 2)
  scripts/swift-test.sh                  runs any package's tests                          (Task 3)
  scripts/test-core.sh                   wrapper: TranslatorCore                           (Task 3)
  scripts/test-engines.sh                wrapper: TranslatorEngines                        (Task 3)
  scripts/eval-gemma.sh                  builds and runs engine-eval over Fixtures/        (Task 7)
  TranslatorCore/
    Sources/TranslatorCore/WAVDecoder.swift    16-bit mono PCM out of any RIFF/WAVE    (Task 1)
    Tests/TranslatorCoreTests/WAVDecoderTests.swift                                     (Task 1)
  TranslatorEngines/
    Package.swift                                                                       (Tasks 4, 6, 7)
    Sources/GemmaEngine/
      ConversationLease.swift            safe ownership of one LiteRT-LM conversation     (Task 4)
      LiteRTGemmaModel.swift             TranslationModel on LiteRT-LM, plus Settings      (Task 5)
    Sources/FixtureEval/
      Fixture.swift                      one entry of Fixtures/fixtures.json, and its audio (Task 6)
      Evaluation.swift                   one fixture through a fresh TranslationPipeline    (Task 6)
      Scoring.swift                      transcript similarity, number check                (Task 6)
      Report.swift                       per-fixture lines, summary table, JSON record      (Task 6)
    Sources/EngineEval/
      EngineEval.swift                   entry point: load Gemma, run fixtures, report      (Task 7)
      Options.swift                      command line                                       (Task 7)
    Tests/GemmaEngineTests/
      ConversationLeaseTests.swift                                                      (Task 4)
      GemmaSettingsTests.swift                                                          (Task 5)
      LiteRTGemmaModelTests.swift        real model; runs only with GEMMA_MODEL           (Task 5)
    Tests/FixtureEvalTests/FixtureEvalTests.swift                                       (Task 6)
    Tests/EngineEvalTests/EngineEvalTests.swift                                         (Task 7)
```

---

### Task 1: WAVDecoder

The eval reads the fixture WAVs and gives their samples to `TranslationPipeline.submit`, so it has to decode them. macOS `say` writes a 4 KB `FLLR` chunk between `fmt ` and `data`, so the decoder walks the chunks instead of assuming a 44-byte header.

**Files:**
- Create: `TranslatorCore/Sources/TranslatorCore/WAVDecoder.swift`
- Test: `TranslatorCore/Tests/TranslatorCoreTests/WAVDecoderTests.swift`

- [ ] **Step 1: Write the failing tests**

```swift
import Foundation
import Testing
import TranslatorCore

@Suite struct WAVDecoderTests {
    @Test func readsBackWhatTheEncoderWrote() throws {
        let samples: [Int16] = [0, 1, -1, .max, .min, 1234]
        let decoded = try WAVDecoder.decode(WAVEncoder.encode(samples, sampleRate: 16_000))
        #expect(decoded.samples == samples)
        #expect(decoded.sampleRate == 16_000)
    }

    @Test func skipsUnknownChunksIncludingOddSizedOnes() throws {
        let wav = riff(pcmFormat() + chunk("FLLR", [7, 7, 7]) + chunk("data", [0x01, 0x00, 0xFE, 0xFF]))
        #expect(try WAVDecoder.decode(wav).samples == [1, -2])
    }

    @Test func readsTheMacOSSayFixtures() throws {
        // `say` puts a 4 KB "FLLR" chunk between "fmt " and "data".
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()  // TranslatorCoreTests
            .deletingLastPathComponent()  // Tests
            .deletingLastPathComponent()  // TranslatorCore
            .deletingLastPathComponent()  // repo root
            .appendingPathComponent("Fixtures/wav/en-01.wav")
        let decoded = try WAVDecoder.decode(Data(contentsOf: url))
        #expect(decoded.sampleRate == 16_000)
        #expect(decoded.samples.count > 8_000)  // "Nice to meet you." is longer than half a second
    }

    @Test func readsWhatIsThereWhenTheDataSizeIsTooLarge() throws {
        var data = chunk("data", [0x01, 0x00, 0xFE, 0xFF])
        data[4] = 100  // claims 100 bytes; only 4 follow
        #expect(try WAVDecoder.decode(riff(pcmFormat() + data)).samples == [1, -2])
    }

    @Test func rejectsDataThatIsNotWAV() {
        #expect(throws: WAVDecodeError.notWAV) { try WAVDecoder.decode(Data("not a wav file".utf8)) }
        #expect(throws: WAVDecodeError.notWAV) { try WAVDecoder.decode(Data()) }
    }

    @Test func rejectsFormatsOtherThan16BitMonoPCM() {
        let cases: [([UInt8], String)] = [
            (pcmFormat(channels: 2), "2 channels"),
            (pcmFormat(bitsPerSample: 8), "8-bit samples"),
            (pcmFormat(tag: 3, bitsPerSample: 32), "format tag 3"),
        ]
        for (format, reason) in cases {
            #expect(throws: WAVDecodeError.unsupportedFormat(reason)) {
                try WAVDecoder.decode(riff(format + chunk("data", [0, 0])))
            }
        }
    }

    @Test func reportsAMissingChunk() {
        #expect(throws: WAVDecodeError.missingChunk("data")) { try WAVDecoder.decode(riff(pcmFormat())) }
        #expect(throws: WAVDecodeError.missingChunk("fmt ")) { try WAVDecoder.decode(riff(chunk("data", [0, 0]))) }
    }
}

/// One RIFF chunk: id, little-endian size, body, and a pad byte if the body is odd.
private func chunk(_ id: String, _ body: [UInt8]) -> [UInt8] {
    Array(id.utf8) + littleEndian(UInt32(body.count)) + body + (body.count % 2 == 1 ? [0] : [])
}

private func pcmFormat(tag: UInt16 = 1, channels: UInt16 = 1, bitsPerSample: UInt16 = 16) -> [UInt8] {
    let sampleRate: UInt32 = 16_000
    let blockAlign = channels * bitsPerSample / 8
    return chunk("fmt ", littleEndian(tag) + littleEndian(channels) + littleEndian(sampleRate)
        + littleEndian(sampleRate * UInt32(blockAlign)) + littleEndian(blockAlign) + littleEndian(bitsPerSample))
}

private func riff(_ chunks: [UInt8]) -> Data {
    Data(Array("RIFF".utf8) + littleEndian(UInt32(4 + chunks.count)) + Array("WAVE".utf8) + chunks)
}

private func littleEndian<T: FixedWidthInteger>(_ value: T) -> [UInt8] {
    withUnsafeBytes(of: value.littleEndian) { Array($0) }
}
```

- [ ] **Step 2: Run them and confirm they fail**

Run: `scripts/test-core.sh --filter WAVDecoderTests`
Expected: compile errors `cannot find 'WAVDecoder' in scope` and `cannot find 'WAVDecodeError' in scope`.

- [ ] **Step 3: Implement**

```swift
import Foundation

public enum WAVDecodeError: Error, Equatable {
    /// The data doesn't start with a RIFF/WAVE header.
    case notWAV
    /// The file has no "fmt " chunk, or no "data" chunk after it.
    case missingChunk(String)
    /// Anything other than 16-bit mono integer PCM.
    case unsupportedFormat(String)
}

/// Reads 16-bit mono PCM out of a RIFF/WAVE file: the reverse of WAVEncoder, for
/// files from other writers. It skips chunks it doesn't need; macOS `say`, which
/// made the test fixtures, puts a 4 KB "FLLR" chunk before the audio.
public enum WAVDecoder {
    public static func decode(_ data: Data) throws -> (samples: [Int16], sampleRate: Int) {
        let bytes = [UInt8](data)
        guard bytes.count >= 12, ascii(bytes, at: 0) == "RIFF", ascii(bytes, at: 8) == "WAVE" else {
            throw WAVDecodeError.notWAV
        }
        var format: (tag: UInt16, channels: UInt16, sampleRate: UInt32, bitsPerSample: UInt16)?
        var offset = 12
        while offset + 8 <= bytes.count {
            let id = ascii(bytes, at: offset)
            let size = Int(uint32(bytes, at: offset + 4))
            let body = offset + 8
            switch id {
            case "fmt ":
                guard size >= 16, body + 16 <= bytes.count else { throw WAVDecodeError.missingChunk("fmt ") }
                format = (
                    tag: uint16(bytes, at: body),
                    channels: uint16(bytes, at: body + 2),
                    sampleRate: uint32(bytes, at: body + 4),
                    bitsPerSample: uint16(bytes, at: body + 14)
                )
            case "data":
                guard let format else { throw WAVDecodeError.missingChunk("fmt ") }
                guard format.tag == 1 else { throw WAVDecodeError.unsupportedFormat("format tag \(format.tag)") }
                guard format.channels == 1 else { throw WAVDecodeError.unsupportedFormat("\(format.channels) channels") }
                guard format.bitsPerSample == 16 else {
                    throw WAVDecodeError.unsupportedFormat("\(format.bitsPerSample)-bit samples")
                }
                // Writers that stream can leave the size too large; read what's there.
                let end = min(body + size, bytes.count)
                let samples = stride(from: body, to: end - 1, by: 2).map { Int16(bitPattern: uint16(bytes, at: $0)) }
                return (samples, Int(format.sampleRate))
            default:
                break
            }
            offset = body + size + size % 2  // chunks are padded to an even size
        }
        throw WAVDecodeError.missingChunk(format == nil ? "fmt " : "data")
    }

    private static func ascii(_ bytes: [UInt8], at offset: Int) -> String {
        String(decoding: bytes[offset..<offset + 4], as: UTF8.self)
    }

    private static func uint16(_ bytes: [UInt8], at offset: Int) -> UInt16 {
        UInt16(bytes[offset]) | UInt16(bytes[offset + 1]) << 8
    }

    private static func uint32(_ bytes: [UInt8], at offset: Int) -> UInt32 {
        UInt32(uint16(bytes, at: offset)) | UInt32(uint16(bytes, at: offset + 2)) << 16
    }
}
```

- [ ] **Step 4: Run the tests and confirm they pass**

Run: `scripts/test-core.sh --filter WAVDecoderTests`
Expected: 7 tests pass. Then run `scripts/test-core.sh` and expect the whole suite to pass.

- [ ] **Step 5: Commit**

```bash
git add TranslatorCore
git commit -m "Add a WAV decoder that skips unknown chunks"
```

---

### Task 2: Accepted number renderings in the fixtures

**Status:** done. This landed on `feature/translator-core` as 3aa6846, so `Fixtures/fixtures.json` already has these renderings. Skip to Task 3.

Phase 0 showed that numbers are where Gemma 4 E2B goes wrong. A digits-only check can't tell a correct "twenty-five dollars" from a wrong "sette e quindici" (7:15). So each number phrase now lists the renderings of its number that count as right in the target language. The Python harness in `tools/mac-eval` ignores the new field.

**Files:**
- Modify: `Fixtures/fixtures.json`, the 10 lines with ids `en-08`, `en-09`, `es-08`, `es-09`, `hi-08`, `hi-09`, `fr-08`, `fr-09`, `it-08` and `it-09`.

- [ ] **Step 1: Replace those 10 lines with these.** Each line keeps its place and its trailing comma; nothing else changes.

```json
  {"id": "en-08", "language": "English", "voice": "Samantha", "target": "Italian", "text": "The train leaves at 7:45.", "numbers": ["7:45", "7.45", "sette e quarantacinque", "sette e quaranta cinque", "sette e quaranta e cinque", "sette e tre quarti", "otto meno un quarto", "otto meno quindici"]},
  {"id": "en-09", "language": "English", "voice": "Samantha", "target": "Spanish", "text": "It costs 25 dollars.", "numbers": ["25", "veinticinco"]},
  {"id": "es-08", "language": "Spanish", "voice": "Paulina", "target": "English", "text": "El tren sale a las 7:45.", "numbers": ["7:45", "seven forty-five", "quarter to eight"]},
  {"id": "es-09", "language": "Spanish", "voice": "Paulina", "target": "English", "text": "Esto cuesta 25 dólares.", "numbers": ["25", "twenty-five"]},
  {"id": "hi-08", "language": "Hindi", "voice": "Lekha", "target": "English", "text": "ट्रेन 7:45 बजे निकलती है।", "numbers": ["7:45", "seven forty-five", "quarter to eight"]},
  {"id": "hi-09", "language": "Hindi", "voice": "Lekha", "target": "English", "text": "इसकी कीमत 25 डॉलर है।", "numbers": ["25", "twenty-five"]},
  {"id": "fr-08", "language": "French", "voice": "Thomas", "target": "English", "text": "Le train part à 7 h 45.", "numbers": ["7:45", "seven forty-five", "quarter to eight"]},
  {"id": "fr-09", "language": "French", "voice": "Thomas", "target": "English", "text": "Ça coûte 25 dollars.", "numbers": ["25", "twenty-five"]},
  {"id": "it-08", "language": "Italian", "voice": "Alice", "target": "English", "text": "Il treno parte alle 7:45.", "numbers": ["7:45", "seven forty-five", "quarter to eight"]},
  {"id": "it-09", "language": "Italian", "voice": "Alice", "target": "English", "text": "Questo costa 25 dollari.", "numbers": ["25", "twenty-five"]},
```

- [ ] **Step 2: Check the file**

Run: `/usr/bin/python3 -I -c 'import json; f = json.load(open("Fixtures/fixtures.json")); print(len(f), sum("numbers" in x for x in f))'`
Expected: `50 10`

Run: `git diff --stat`
Expected: `Fixtures/fixtures.json | 20 ++++++++++----------`

- [ ] **Step 3: Commit**

```bash
git add Fixtures/fixtures.json
git commit -m "List the accepted renderings of each fixture's number"
```

---

### Task 3: One test script for every package

TranslatorEngines needs the same Command Line Tools workaround as TranslatorCore. It also needs `GIT_LFS_SKIP_SMUDGE=1`, because LiteRT-LM's repository keeps large test files in Git LFS and SwiftPM only needs its sources. The logic moves into one script, and the two per-package scripts become wrappers.

**Files:**
- Create: `scripts/swift-test.sh`
- Modify: `scripts/test-core.sh` (replace the whole file)
- Create: `scripts/test-engines.sh`

- [ ] **Step 1: Write `scripts/swift-test.sh`**

```bash
#!/usr/bin/env bash
# Runs one package's tests: scripts/swift-test.sh <package-dir> [swift test arguments]
#
# With only the Command Line Tools installed (no Xcode), SwiftPM's default build
# system can't start and Swift Testing isn't on the default search paths, so we
# use the native build system and point it at the CLT's Testing framework.
#
# That branch is a stopgap for machines without Xcode (`--build-system native`
# is deprecated). Once Xcode is installed and selected with `xcode-select -s`,
# the script uses plain `swift test`.
set -euo pipefail
package="${1:?usage: swift-test.sh <package-dir> [swift test arguments]}"
shift
cd "$(dirname "$0")/../$package"

# LiteRT-LM's repository keeps large test files in Git LFS. SwiftPM only needs
# its sources, so don't download them.
export GIT_LFS_SKIP_SMUDGE=1

developer_dir="$(xcode-select -p)"
if [[ "$developer_dir" == *CommandLineTools* ]]; then
  frameworks="$developer_dir/Library/Developer/Frameworks"
  libs="$developer_dir/Library/Developer/usr/lib"
  exec swift test --build-system native \
    -Xswiftc -F -Xswiftc "$frameworks" \
    -Xlinker -F -Xlinker "$frameworks" \
    -Xlinker -rpath -Xlinker "$frameworks" \
    -Xlinker -rpath -Xlinker "$libs" \
    "$@"
fi
exec swift test "$@"
```

- [ ] **Step 2: Replace `scripts/test-core.sh` with**

```bash
#!/usr/bin/env bash
# Runs the TranslatorCore package tests. Extra arguments go to `swift test`.
exec "$(dirname "$0")/swift-test.sh" TranslatorCore "$@"
```

- [ ] **Step 3: Write `scripts/test-engines.sh`**

```bash
#!/usr/bin/env bash
# Runs the TranslatorEngines package tests. Extra arguments go to `swift test`.
# The tests that load Gemma run only when GEMMA_MODEL points at a .litertlm file:
#   GEMMA_MODEL=~/models/gemma-4-E2B-it.litertlm scripts/test-engines.sh
exec "$(dirname "$0")/swift-test.sh" TranslatorEngines "$@"
```

- [ ] **Step 4: Make them executable and check TranslatorCore still passes**

Run: `chmod +x scripts/*.sh && bash -n scripts/swift-test.sh && scripts/test-core.sh`
Expected: the whole TranslatorCore suite passes, as before.

- [ ] **Step 5: Commit**

```bash
git add scripts
git commit -m "Share one test script between packages"
```

`scripts/test-engines.sh` can't run until Task 4 creates the package.

---

### Task 4: TranslatorEngines package and ConversationLease

`ConversationLease` holds the only reference our code keeps to one phrase's LiteRT-LM conversation. It frees the conversation on our side once LiteRT-LM's callback has let go, and it makes a cancel stick even when it lands while generation is starting. It is generic, so these rules are tested without the model.

**Files:**
- Create: `TranslatorEngines/Package.swift`
- Create: `TranslatorEngines/Sources/GemmaEngine/ConversationLease.swift`
- Test: `TranslatorEngines/Tests/GemmaEngineTests/ConversationLeaseTests.swift`

- [ ] **Step 1: Write the package manifest.** `FixtureEval` is added in Task 6 and `EngineEval` in Task 7.

```swift
// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "TranslatorEngines",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "GemmaEngine", targets: ["GemmaEngine"]),
    ],
    dependencies: [
        .package(path: "../TranslatorCore"),
        .package(url: "https://github.com/google-ai-edge/LiteRT-LM", exact: "0.18.0"),
    ],
    targets: [
        .target(name: "GemmaEngine", dependencies: [
            "TranslatorCore",
            .product(name: "LiteRTLM", package: "LiteRT-LM"),
        ]),
        .testTarget(name: "GemmaEngineTests", dependencies: [
            "GemmaEngine",
            "TranslatorCore",
            .product(name: "LiteRTLM", package: "LiteRT-LM"),
        ]),
    ]
)
```

- [ ] **Step 2: Write the failing tests**

```swift
import Foundation
import Testing
@testable import GemmaEngine

@Suite struct ConversationLeaseTests {
    @Test func startHandsTheObjectToTheBody() throws {
        let object = Tracked()
        let lease = ConversationLease(object, cancel: { _ in })
        #expect(try lease.start { $0 } === object)
    }

    @Test func startRefusesOnceCancelled() {
        let cancels = Log()
        let lease = ConversationLease(Tracked(), cancel: { _ in cancels.append("cancel") })
        lease.cancel()
        #expect(throws: CancellationError.self) {
            try lease.start { _ in Issue.record("started after a cancel") }
        }
        #expect(cancels.entries == ["cancel"])
    }

    @Test func aCancelThatLandsWhileStartingIsSentAgainAfterward() throws {
        let cancels = Log()
        let lease = ConversationLease(Tracked(), cancel: { _ in cancels.append("cancel") })
        // The first cancel finds nothing to stop yet; start re-sends it once generation exists.
        try lease.start { _ in lease.cancel() }
        #expect(cancels.entries == ["cancel", "cancel"])
    }

    @Test func releaseFreesTheObjectWhenNothingElseHoldsIt() async {
        let log = Log()
        let lease = ConversationLease(Tracked { log.append("freed") }, cancel: { _ in })
        await lease.release()
        log.append("released")
        #expect(log.entries == ["freed", "released"])
    }

    @Test func releaseWaitsForTheOtherOwnerAndFreesTheObjectItself() async {
        let log = Log()
        var object: Tracked? = Tracked { log.append("freed") }
        let lease = ConversationLease(object!, cancel: { _ in })
        // Stands in for LiteRT-LM's stream callback, which lets go of its reference late.
        let callback = Holder(object!)
        object = nil
        Task.detached {
            try? await Task.sleep(for: .milliseconds(50))
            log.append("callback let go")
            callback.drop()
        }
        await lease.release()
        log.append("released")
        // Freed inside release(), after the callback let go: never on the callback's side.
        #expect(log.entries == ["callback let go", "freed", "released"])
    }
}

private final class Tracked: Sendable {
    private let onDeinit: @Sendable () -> Void

    init(onDeinit: @escaping @Sendable () -> Void = {}) {
        self.onDeinit = onDeinit
    }

    deinit { onDeinit() }
}

private final class Holder: @unchecked Sendable {
    private let lock = NSLock()
    private var object: Tracked?

    init(_ object: Tracked) {
        self.object = object
    }

    func drop() {
        lock.withLock { object = nil }
    }
}

private final class Log: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [String] = []

    func append(_ entry: String) {
        lock.withLock { recorded.append(entry) }
    }

    var entries: [String] { lock.withLock { recorded } }
}
```

- [ ] **Step 3: Run them and confirm they fail**

Run: `scripts/test-engines.sh`
Expected:
- The first run resolves LiteRT-LM 0.18.0 and downloads its prebuilt framework (about 1 minute).
- The build then fails. SwiftPM either reports that `GemmaEngine` has no source files yet, or, once an empty `ConversationLease.swift` exists, says `cannot find 'ConversationLease' in scope`.

- [ ] **Step 4: Implement**

```swift
import Foundation

/// Holds our only reference to one phrase's LiteRT-LM conversation, and frees it
/// safely. Generic so the rules can be tested without the model.
///
/// It works around two things LiteRT-LM 0.18.0 does:
/// - **Freeing on the wrong thread stalls the engine.** The stream's final callback
///   releases its own reference to the conversation. If that is the last one, the
///   conversation is destroyed on LiteRT-LM's callback thread. Its destructor then
///   waits for that same thread, and the whole engine stalls for 10 minutes.
///   `release()` therefore frees the conversation here, once the callback has let go.
/// - **An early cancel finds nothing to stop.** A cancel that lands before the
///   message is queued does nothing. `start` refuses to begin after a cancel, and
///   re-sends a cancel that arrived while it was starting.
final class ConversationLease<Object: AnyObject & Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var object: Object?  // guarded by lock
    private var isCancelled = false  // guarded by lock
    private let sendCancel: @Sendable (Object) -> Void

    init(_ object: Object, cancel: @escaping @Sendable (Object) -> Void) {
        self.object = object
        self.sendCancel = cancel
    }

    /// Runs `body` (which starts generation) unless the lease was cancelled first.
    func start<Result>(_ body: (Object) throws -> Result) throws -> Result {
        let object = try lock.withLock {
            guard !isCancelled, let object else { throw CancellationError() }
            return object
        }
        let result = try body(object)
        if lock.withLock({ isCancelled }) {
            sendCancel(object)
        }
        return result
    }

    func cancel() {
        let object = lock.withLock {
            isCancelled = true
            return self.object
        }
        if let object {
            sendCancel(object)
        }
    }

    /// Frees the object on this task once every other reference is gone. Call it
    /// after the stream has ended.
    func release() async {
        for _ in 0..<5_000 {
            let released = lock.withLock {
                guard object == nil || isKnownUniquelyReferenced(&object) else { return false }
                object = nil
                return true
            }
            if released { return }
            try? await Task.sleep(for: .milliseconds(1))
        }
        // Still shared after 5 s, which shouldn't happen. Let the other owner free it.
        lock.withLock { object = nil }
    }
}
```

- [ ] **Step 5: Run the tests and confirm they pass**

Run: `scripts/test-engines.sh`
Expected: 5 tests pass. `releaseWaitsForTheOtherOwnerAndFreesTheObjectItself` takes about 50 ms.

- [ ] **Step 6: Commit**

```bash
git add TranslatorEngines
git commit -m "Add TranslatorEngines with a safe owner for LiteRT-LM conversations"
```

---

### Task 5: LiteRTGemmaModel

How the adapter works:
- Each phrase gets a fresh `Conversation`. LiteRT-LM has no reset, and the svc's context already travels in the user prompt.
- The WAV goes in as bytes (`.audioData`), so no temporary files are needed. It was measured as fast as `.audioFile` and gave the same output.
- Thinking is off.
- By default the seed is fresh for each phrase. LiteRT-LM's own default is a fixed 0, which makes the same audio always produce the same text.

**Files:**
- Create: `TranslatorEngines/Sources/GemmaEngine/LiteRTGemmaModel.swift`
- Test: `TranslatorEngines/Tests/GemmaEngineTests/GemmaSettingsTests.swift`
- Test: `TranslatorEngines/Tests/GemmaEngineTests/LiteRTGemmaModelTests.swift`

- [ ] **Step 1: Write the settings tests.** They don't need the model.

```swift
import Foundation
import LiteRTLM
import Testing
@testable import GemmaEngine

@Suite struct GemmaSettingsTests {
    @Test func defaultsSuitThePhone() {
        let settings = LiteRTGemmaModel.Settings()
        #expect(settings.backend == .gpu)
        #expect(settings.activation == .automatic)
        #expect(settings.seed == nil)
        #expect(!settings.audioFirst)
    }

    @Test func activationMapsToLiteRT() {
        var settings = LiteRTGemmaModel.Settings()
        #expect(settings.activationDataType == nil)
        settings.activation = .float16
        #expect(settings.activationDataType == .float16)
        settings.activation = .float32
        #expect(settings.activationDataType == .float32)
    }

    @Test func aFixedSeedIsUsedAsIs() {
        var settings = LiteRTGemmaModel.Settings()
        settings.seed = 7
        #expect(settings.samplerSeed() == 7)
    }

    @Test func withoutASeedEachPhraseGetsAFreshOneThatFitsLiteRT() {
        let seeds = (0..<20).map { _ in LiteRTGemmaModel.Settings().samplerSeed() }
        #expect(Set(seeds).count > 1)
        #expect(seeds.allSatisfy { (0...Int(Int32.max)).contains($0) })
    }

    @Test func textComesBeforeAudioUnlessAudioFirst() {
        var settings = LiteRTGemmaModel.Settings()
        let wav = Data([1, 2, 3])
        let textFirst = settings.userContents(userPrompt: "hi", audioWAV: wav)
        #expect(textFirst.count == 2)
        if case .text(let text) = textFirst[0] { #expect(text == "hi") } else { Issue.record("expected text first") }
        if case .audioData(let data) = textFirst[1] { #expect(data == wav) } else { Issue.record("expected audio second") }

        settings.audioFirst = true
        let audioFirst = settings.userContents(userPrompt: "hi", audioWAV: wav)
        #expect(audioFirst.count == 2)
        if case .audioData = audioFirst[0] {} else { Issue.record("expected audio first") }
        if case .text = audioFirst[1] {} else { Issue.record("expected text second") }
    }
}
```

- [ ] **Step 2: Write the real-model tests.** They run only with `GEMMA_MODEL`.

```swift
import Foundation
import Testing
import TranslatorCore
@testable import GemmaEngine

/// These load the real model, so they run only when GEMMA_MODEL points at a
/// `.litertlm` file:
///
///     GEMMA_MODEL=~/models/gemma-4-E2B-it.litertlm scripts/test-engines.sh
///
/// The time limit makes a stalled engine fail a test instead of hanging the run.
@Suite(
    .serialized,
    .timeLimit(.minutes(1)),
    .enabled(if: RealModel.url != nil, "set GEMMA_MODEL to a .litertlm file")
)
struct LiteRTGemmaModelTests {
    /// About 30 s of output on a Mac CPU, unless something stops it.
    static let longAnswer = "Repeat the word hello 400 times, separated by spaces. Never stop early."

    @Test func transcribesAndTranslatesASpokenPhrase() async throws {
        let model = try await RealModel.load()
        let parsed = try await RealModel.translateHotelPhrase(model)
        #expect(parsed.source.lowercased().contains("hotel"))
        #expect(parsed.target.lowercased().contains("hotel"))
    }

    @Test func cancellingStopsLiteRTPromptlyAndTheModelStaysUsable() async throws {
        let model = try await RealModel.load(maxOutputTokens: 1024)
        let (firstText, firstTextSink) = AsyncStream.makeStream(of: Void.self)
        let generation = Task {
            try await model.generate(
                audioWAV: try RealModel.fixture("en-05"),
                systemPrompt: Self.longAnswer,
                userPrompt: "Begin."
            ) { _ in firstTextSink.yield() }
        }
        for await _ in firstText { break }

        let cancelledAt = ContinuousClock.now
        generation.cancel()
        // generate() returns only once LiteRT-LM has actually stopped.
        await #expect(throws: CancellationError.self) { try await generation.value }
        #expect(cancelledAt.duration(to: .now) < .seconds(2))

        let parsed = try await RealModel.translateHotelPhrase(model)
        #expect(parsed.source.lowercased().contains("hotel"))
    }

    @Test func droppingTheStreamStopsLiteRT() async throws {
        let model = try await RealModel.load(maxOutputTokens: 1024)
        let wav = try RealModel.fixture("en-05")
        func readOnePiece() async throws {
            for try await _ in model.translate(audioWAV: wav, systemPrompt: Self.longAnswer, userPrompt: "Begin.") {
                break
            }
        }
        try await readOnePiece()

        // Had the long answer gone on, this phrase would wait behind it.
        let start = ContinuousClock.now
        _ = try await RealModel.translateHotelPhrase(model)
        #expect(start.duration(to: .now) < .seconds(10))
    }
}

enum RealModel {
    static let url: URL? = ProcessInfo.processInfo.environment["GEMMA_MODEL"]
        .map { URL(fileURLWithPath: NSString(string: $0).expandingTildeInPath) }

    /// The repo's Fixtures/wav, found from this file's location.
    static let fixtures = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()  // GemmaEngineTests
        .deletingLastPathComponent()  // Tests
        .deletingLastPathComponent()  // TranslatorEngines
        .deletingLastPathComponent()  // repo root
        .appendingPathComponent("Fixtures/wav")

    static func fixture(_ id: String) throws -> Data {
        try Data(contentsOf: fixtures.appendingPathComponent("\(id).wav"))
    }

    static func load(maxOutputTokens: Int = 256) async throws -> LiteRTGemmaModel {
        var settings = LiteRTGemmaModel.Settings()
        settings.backend = .cpu
        settings.seed = 0
        settings.maxOutputTokens = maxOutputTokens
        return try await LiteRTGemmaModel.load(
            modelURL: try #require(url),
            cacheDirectory: FileManager.default.temporaryDirectory.appendingPathComponent("litert-cache"),
            settings: settings
        )
    }

    /// Fixture en-05 says "Can you help me find my hotel?".
    static func translateHotelPhrase(_ model: LiteRTGemmaModel) async throws -> ParsedTranslation {
        let prompts = PromptBuilder().build(context: [], direction: Direction(source: .english, target: .spanish))
        var raw = ""
        for try await piece in model.translate(audioWAV: try fixture("en-05"), systemPrompt: prompts.system, userPrompt: prompts.user) {
            raw += piece
        }
        return try TranslationParser.parse(raw)
    }
}
```

- [ ] **Step 3: Run them and confirm they fail**

Run: `scripts/test-engines.sh`
Expected: compile error `cannot find 'LiteRTGemmaModel' in scope`.

- [ ] **Step 4: Implement**

```swift
import Foundation
import LiteRTLM
import TranslatorCore

/// Gemma 4 (E2B or E4B, a `.litertlm` file) on LiteRT-LM, as the pipeline's
/// `TranslationModel`.
///
/// One `Engine` holds the loaded weights for the life of this object. Each phrase
/// gets a fresh `Conversation`: LiteRT-LM has no way to reset one, and the svc's
/// context already travels in the user prompt.
public final class LiteRTGemmaModel: TranslationModel {
    public struct Settings: Sendable, Equatable {
        public enum Backend: String, Sendable, CaseIterable {
            case gpu, cpu
        }

        /// Activation precision. `automatic` lets LiteRT-LM choose (float16 on the GPU).
        /// `float32` works around LiteRT-LM's float16 digit corruption on Metal.
        public enum Activation: String, Sendable, CaseIterable {
            case automatic, float16, float32
        }

        public var backend = Backend.gpu
        public var activation = Activation.automatic
        /// LiteRT-LM's token budget: prompts, audio and output must fit in it.
        public var maxNumTokens = 2048
        public var maxOutputTokens = 256
        public var topK = 64
        public var topP: Float = 0.95
        public var temperature: Float = 1.0
        /// nil draws a new seed for every phrase. LiteRT-LM's default is a fixed 0,
        /// which makes the same audio always produce the same text.
        public var seed: Int32?
        /// Puts the audio before the text in the user message. The svc sends the text first.
        public var audioFirst = false

        public init() {}

        var engineBackend: LiteRTLM.Backend {
            backend == .gpu ? .gpu : .cpu()
        }

        var activationDataType: ActivationDataType? {
            switch activation {
            case .automatic: nil
            case .float16: .float16
            case .float32: .float32
            }
        }

        func samplerSeed() -> Int {
            Int(seed ?? Int32.random(in: 0...Int32.max))
        }

        func userContents(userPrompt: String, audioWAV: Data) -> [Content] {
            let text = Content.text(userPrompt)
            let audio = Content.audioData(audioWAV)
            return audioFirst ? [audio, text] : [text, audio]
        }
    }

    public let settings: Settings
    private let engine: Engine

    private init(engine: Engine, settings: Settings) {
        self.engine = engine
        self.settings = settings
    }

    /// Loads the model. This takes seconds, and longer the first time, while LiteRT-LM
    /// fills `cacheDirectory`.
    public static func load(
        modelURL: URL,
        cacheDirectory: URL,
        settings: Settings = Settings()
    ) async throws -> LiteRTGemmaModel {
        try FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
        let engine = Engine(engineConfig: try EngineConfig(
            modelPath: modelURL.path,
            backend: settings.engineBackend,
            audioBackend: .cpu(),  // LiteRT-LM runs Gemma's audio encoder on the CPU only.
            maxNumTokens: settings.maxNumTokens,
            cacheDir: cacheDirectory.path,
            activationDataType: settings.activationDataType
        ))
        try await engine.initialize()
        return LiteRTGemmaModel(engine: engine, settings: settings)
    }

    public func translate(audioWAV: Data, systemPrompt: String, userPrompt: String) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try await generate(audioWAV: audioWAV, systemPrompt: systemPrompt, userPrompt: userPrompt) {
                        continuation.yield($0)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Runs one phrase, passing each piece of text to `onText`. Cancelling the calling
    /// task stops LiteRT-LM. Either way, this returns only after LiteRT-LM has finished
    /// with the phrase, so the engine is idle again.
    func generate(
        audioWAV: Data,
        systemPrompt: String,
        userPrompt: String,
        onText: @escaping @Sendable (String) -> Void
    ) async throws {
        let settings = self.settings
        let lease = ConversationLease(
            try await engine.createConversation(with: ConversationConfig(
                systemMessage: Message(systemPrompt, role: .system),
                samplerConfig: try SamplerConfig(
                    topK: settings.topK,
                    topP: settings.topP,
                    temperature: settings.temperature,
                    seed: settings.samplerSeed()
                ),
                thinkingConfig: ThinkingConfig(enableThinking: false)
            )),
            cancel: { try? $0.cancel() }
        )
        // LiteRT-LM's stream stops yielding as soon as the task reading it is cancelled,
        // but generation goes on until `cancel()` takes effect. So it's read to its end on
        // a task that the caller's cancellation doesn't reach.
        let reader = Task.detached {
            do {
                let message = Message(contents: settings.userContents(userPrompt: userPrompt, audioWAV: audioWAV))
                let stream = try lease.start { $0.sendMessageStream(message, maxOutputTokens: settings.maxOutputTokens) }
                for try await chunk in stream {
                    onText(chunk.toString)
                }
                await lease.release()
            } catch {
                await lease.release()
                throw error
            }
        }
        do {
            try await withTaskCancellationHandler {
                try await reader.value
            } onCancel: {
                lease.cancel()
            }
        } catch {
            // A cancelled phrase ends with LiteRT-LM's own "CANCELLED" error.
            throw Task.isCancelled ? CancellationError() : error
        }
        try Task.checkCancellation()
    }
}
```

- [ ] **Step 5: Run the tests without the model**

Run: `scripts/test-engines.sh`
Expected:
- 10 tests pass (5 lease, 5 settings).
- `LiteRTGemmaModelTests` is skipped with "set GEMMA_MODEL to a .litertlm file".
- No compiler warnings other than the `--build-system native` deprecation notice.

- [ ] **Step 6: Run the tests with the model**

Run: `GEMMA_MODEL=<path to gemma-4-E2B-it.litertlm> scripts/test-engines.sh`
Expected:
- 13 tests pass, in roughly 5–10 s on an M-series Mac.
- `cancellingStopsLiteRTPromptlyAndTheModelStaysUsable` cancels about 30 s of output and finishes in about 2 s.

If a real-model test hangs until its 1-minute limit, or the log shows `DEADLINE_EXCEEDED ... callback_thread_pool`, a `Conversation` was freed on LiteRT-LM's callback thread. Check that `generate` never keeps its own reference to the conversation outside the lease.

- [ ] **Step 7: Commit**

```bash
git add TranslatorEngines
git commit -m "Add the Gemma adapter on LiteRT-LM"
```

---

### Task 6: FixtureEval

`FixtureEval` sends one fixture through a fresh `TranslationPipeline`, so no context carries over, and scores what comes back:
- whether the answer parsed and validated;
- how close the transcript is to the fixture text;
- whether the phrase's number survived, checked against the renderings added in Task 2;
- latency.

It takes any `TranslationModel` and `SpeechSynthesizer`, so the tests use a canned model. Gemma comes in with the command-line tool in Task 7, and the app's Diagnostics screen will reuse the library later.

**Files:**
- Modify: `TranslatorEngines/Package.swift` (replace the whole file)
- Create: `TranslatorEngines/Sources/FixtureEval/Fixture.swift`
- Create: `TranslatorEngines/Sources/FixtureEval/Scoring.swift`
- Create: `TranslatorEngines/Sources/FixtureEval/Report.swift`
- Create: `TranslatorEngines/Sources/FixtureEval/Evaluation.swift`
- Test: `TranslatorEngines/Tests/FixtureEvalTests/FixtureEvalTests.swift`

- [ ] **Step 1: Replace the package manifest.** `EngineEval` is added in Task 7.

```swift
// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "TranslatorEngines",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "GemmaEngine", targets: ["GemmaEngine"]),
        .library(name: "FixtureEval", targets: ["FixtureEval"]),
    ],
    dependencies: [
        .package(path: "../TranslatorCore"),
        .package(url: "https://github.com/google-ai-edge/LiteRT-LM", exact: "0.18.0"),
    ],
    targets: [
        .target(name: "GemmaEngine", dependencies: [
            "TranslatorCore",
            .product(name: "LiteRTLM", package: "LiteRT-LM"),
        ]),
        .target(name: "FixtureEval", dependencies: ["TranslatorCore"]),
        .testTarget(name: "GemmaEngineTests", dependencies: [
            "GemmaEngine",
            "TranslatorCore",
            .product(name: "LiteRTLM", package: "LiteRT-LM"),
        ]),
        .testTarget(name: "FixtureEvalTests", dependencies: ["FixtureEval", "TranslatorCore"]),
    ]
)
```

- [ ] **Step 2: Write the failing tests**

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

private struct Mute: SpeechSynthesizer {
    func synthesize(_ text: String, language: Language) async throws -> SynthesizedAudio {
        SynthesizedAudio(samples: [], sampleRate: 24_000)
    }
}
```

- [ ] **Step 3: Run them and confirm they fail**

Run: `scripts/test-engines.sh --filter FixtureEvalTests`
Expected: a build failure. The `FixtureEval` target has no sources yet, so SwiftPM reports an error about the missing source files.

- [ ] **Step 4: Write `Fixture.swift`**

```swift
import Foundation
import TranslatorCore

/// One entry of Fixtures/fixtures.json: a phrase recorded with a macOS voice.
public struct Fixture: Decodable, Sendable, Equatable {
    public let id: String
    public let language: String
    public let voice: String
    public let target: String
    public let text: String
    /// Accepted renderings of the phrase's number in the translation, if it has one.
    public let numbers: [String]?

    /// Every fixture listed in `directory`/fixtures.json, in file order.
    public static func all(in directory: URL) throws -> [Fixture] {
        let manifest = directory.appendingPathComponent("fixtures.json")
        return try JSONDecoder().decode([Fixture].self, from: Data(contentsOf: manifest))
    }

    /// The recording, from `directory`/wav/<id>.wav.
    public func audio(in directory: URL) throws -> (samples: [Int16], sampleRate: Int) {
        try WAVDecoder.decode(Data(contentsOf: directory.appendingPathComponent("wav/\(id).wav")))
    }
}
```

- [ ] **Step 5: Write `Scoring.swift`**

```swift
import Foundation

/// How close two texts are, from 0 to 1: one minus their edit distance over the
/// longer length, after `normalized`. Used to compare what Gemma heard with what
/// the fixture says.
public func similarity(_ a: String, _ b: String) -> Double {
    let x = Array(normalized(a))
    let y = Array(normalized(b))
    guard !x.isEmpty || !y.isEmpty else { return 1 }
    var previous = Array(0...y.count)
    for (i, characterX) in x.enumerated() {
        var current = [i + 1] + Array(repeating: 0, count: y.count)
        for (j, characterY) in y.enumerated() {
            current[j + 1] = min(
                previous[j + 1] + 1,
                current[j] + 1,
                previous[j] + (characterX == characterY ? 0 : 1)
            )
        }
        previous = current
    }
    return 1 - Double(previous[y.count]) / Double(max(x.count, y.count))
}

/// Lowercased, with punctuation and symbols turned into spaces (except ":", which
/// times use) and runs of whitespace collapsed.
public func normalized(_ text: String) -> String {
    let separators = CharacterSet.punctuationCharacters.union(.symbols).subtracting(CharacterSet(charactersIn: ":"))
    let scalars = text.lowercased().unicodeScalars.map { separators.contains($0) ? " " : $0 }
    return String(String.UnicodeScalarView(scalars)).split(whereSeparator: \.isWhitespace).joined(separator: " ")
}

/// Whether the translation contains one of the fixture's accepted renderings of
/// its number, e.g. "7:45", "seven forty-five" or "quarter to eight". Whole words
/// only, after `normalized`, so "25" doesn't match "250". Nil when the fixture
/// lists none.
public func numbersRight(translation: String, accepted: [String]) -> Bool? {
    guard !accepted.isEmpty else { return nil }
    let haystack = " \(normalized(translation)) "
    return accepted.contains { haystack.contains(" \(normalized($0)) ") }
}
```

- [ ] **Step 6: Write `Report.swift`**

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
    public let loadSeconds: Double
    public let results: [FixtureResult]

    public init(
        model: String,
        backend: String,
        activation: String,
        prompt: String,
        order: String,
        seed: Int32?,
        loadSeconds: Double,
        results: [FixtureResult]
    ) {
        self.model = model
        self.backend = backend
        self.activation = activation
        self.prompt = prompt
        self.order = order
        self.seed = seed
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
    var lines = [
        "\(left("language", 9))  \(right("parsed", 6))  \(right("valid", 6))  \(right("similarity", 10))  "
            + "\(right("numbers", 7))  \(right("first token", 11))  \(right("total", 7))",
    ]
    for language in languages {
        lines.append(row(language, results.filter { $0.language == language }))
    }
    lines.append(row("All", results))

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

private func row(_ name: String, _ results: [FixtureResult]) -> String {
    let transcribed = results.filter(\.hasTranscript)
    let similarities = transcribed.compactMap(\.similarity)
    let numbers = results.compactMap(\.numbersRight)
    let meanSimilarity = similarities.isEmpty ? "-" : String(format: "%.2f", similarities.reduce(0, +) / Double(similarities.count))
    let numbersCell = numbers.isEmpty ? "-" : "\(numbers.filter { $0 }.count)/\(numbers.count)"
    return "\(left(name, 9))  \(right("\(transcribed.count)/\(results.count)", 6))  "
        + "\(right("\(results.filter { $0.status == .ok }.count)/\(results.count)", 6))  "
        + "\(right(meanSimilarity, 10))  \(right(numbersCell, 7))  "
        + "\(right(seconds(median(results.compactMap(\.firstTokenSeconds))), 11))  "
        + "\(right(seconds(median(results.compactMap(\.modelSeconds))), 7))"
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

- [ ] **Step 7: Write `Evaluation.swift`**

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
public func evaluate(
    _ fixture: Fixture,
    in fixturesDirectory: URL,
    model: any TranslationModel,
    voice: any SpeechSynthesizer,
    preserveNumbers: Bool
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
        case .noSpeech:
            result = FixtureResult(fixture, status: .noSpeech)
        case .unintelligible(_, let raw):
            result = FixtureResult(fixture, status: .unintelligible)
            result.detail = raw
        case .modelError(_, let message):
            result = FixtureResult(fixture, status: .modelError)
            result.detail = message
        default:
            continue events
        }
        break events
    }
    await pipeline.stop()
    result.numbersRight = numbersRight(translation: result.translation ?? "", accepted: fixture.numbers ?? [])
    return result
}
```

- [ ] **Step 8: Run the tests**

Run: `scripts/test-engines.sh`
Expected: 25 tests. 22 pass (5 lease, 5 settings, 12 FixtureEval), and the 3 real-model tests are skipped.

- [ ] **Step 9: Commit**

```bash
git add TranslatorEngines
git commit -m "Add FixtureEval: one fixture through the pipeline, scored"
```

---

### Task 7: engine-eval

`engine-eval` loads Gemma with the chosen settings and runs every fixture (or `--only` some, `--repeat` times) through `FixtureEval`, with the voice skipped. It prints a line per fixture and a summary, and can write all results as JSON. It is the Swift counterpart of `tools/mac-eval`, but it goes through the app's own code: PromptBuilder, WAVEncoder, the pipeline, the parser and validator, and the adapter.

**Files:**
- Modify: `TranslatorEngines/Package.swift` (replace the whole file)
- Create: `TranslatorEngines/Sources/EngineEval/Options.swift`
- Create: `TranslatorEngines/Sources/EngineEval/EngineEval.swift`
- Test: `TranslatorEngines/Tests/EngineEvalTests/EngineEvalTests.swift`
- Create: `scripts/eval-gemma.sh`

- [ ] **Step 1: Replace the package manifest**

```swift
// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "TranslatorEngines",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "GemmaEngine", targets: ["GemmaEngine"]),
        .library(name: "FixtureEval", targets: ["FixtureEval"]),
        .executable(name: "engine-eval", targets: ["EngineEval"]),
    ],
    dependencies: [
        .package(path: "../TranslatorCore"),
        .package(url: "https://github.com/google-ai-edge/LiteRT-LM", exact: "0.18.0"),
    ],
    targets: [
        .target(name: "GemmaEngine", dependencies: [
            "TranslatorCore",
            .product(name: "LiteRTLM", package: "LiteRT-LM"),
        ]),
        .target(name: "FixtureEval", dependencies: ["TranslatorCore"]),
        .executableTarget(name: "EngineEval", dependencies: ["FixtureEval", "GemmaEngine", "TranslatorCore"]),
        .testTarget(name: "GemmaEngineTests", dependencies: [
            "GemmaEngine",
            "TranslatorCore",
            .product(name: "LiteRTLM", package: "LiteRT-LM"),
        ]),
        .testTarget(name: "FixtureEvalTests", dependencies: ["FixtureEval", "TranslatorCore"]),
        .testTarget(name: "EngineEvalTests", dependencies: ["EngineEval"]),
    ]
)
```

- [ ] **Step 2: Write the failing tests**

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
        #expect(options.out == nil)
    }

    @Test func readsEveryOption() throws {
        let options = try Options.parse([
            "--model", "m", "--fixtures", "f", "--backend", "gpu", "--activation", "float32",
            "--svc-prompt", "--audio-first", "--seed", "42", "--only", "en-01,it-08", "--repeat", "5",
            "--out", "r.json",
        ])
        #expect(options.settings.backend == .gpu)
        #expect(options.settings.activation == .float32)
        #expect(!options.preserveNumbers)
        #expect(options.settings.audioFirst)
        #expect(options.settings.seed == 42)
        #expect(options.only == ["en-01", "it-08"])
        #expect(options.repeatCount == 5)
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

Run: `scripts/test-engines.sh --filter EngineEvalTests`
Expected: a build failure, because the `EngineEval` target has no sources yet.

- [ ] **Step 4: Write `Options.swift`**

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
          --out <file.json>                       also write every result as JSON
        """

    var model: URL
    var fixtures: URL
    var settings: LiteRTGemmaModel.Settings
    var preserveNumbers = true
    var only: Set<String> = []
    var repeatCount = 1
    var out: URL?

    static func parse(_ arguments: [String]) throws -> Options {
        var model: URL?
        var fixtures: URL?
        var settings = LiteRTGemmaModel.Settings()
        settings.backend = .cpu  // the phone uses the GPU; on the Mac, the CPU is the reference
        var preserveNumbers = true
        var only: Set<String> = []
        var repeatCount = 1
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
            out: out
        )
    }
}
```

- [ ] **Step 5: Write `EngineEval.swift`**

```swift
import FixtureEval
import Foundation
import GemmaEngine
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
        let loadSeconds = seconds(since: loadStart)
        let prompt = options.preserveNumbers ? "numbers" : "svc"
        let order = settings.audioFirst ? "audio-first" : "text-first"
        let seed = settings.seed.map(String.init) ?? "fresh per phrase"
        print("\(options.model.lastPathComponent)  backend=\(settings.backend.rawValue)  "
            + "activation=\(settings.activation.rawValue)  prompt=\(prompt)  order=\(order)  "
            + "seed=\(seed)  load \(String(format: "%.1f", loadSeconds)) s\n")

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
                    voice: SilentVoice(),
                    preserveNumbers: options.preserveNumbers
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

/// The eval measures the model, so speech is skipped.
struct SilentVoice: SpeechSynthesizer {
    func synthesize(_ text: String, language: Language) async throws -> SynthesizedAudio {
        SynthesizedAudio(samples: [], sampleRate: 24_000)
    }
}

func seconds(since start: ContinuousClock.Instant) -> Double {
    let elapsed = start.duration(to: .now).components
    return Double(elapsed.seconds) + Double(elapsed.attoseconds) * 1e-18
}
```

- [ ] **Step 6: Write `scripts/eval-gemma.sh`**

```bash
#!/usr/bin/env bash
# Runs engine-eval (a release build) over the repo's fixtures. Arguments go to
# engine-eval, and --model is required:
#   scripts/eval-gemma.sh --model ~/models/gemma-4-E2B-it.litertlm --out /tmp/e2b-cpu.json
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root/TranslatorEngines"

# LiteRT-LM's repository keeps large test files in Git LFS. SwiftPM only needs
# its sources, so don't download them.
export GIT_LFS_SKIP_SMUDGE=1

# Without Xcode, SwiftPM's default build system can't start (see swift-test.sh).
native=""
if [[ "$(xcode-select -p)" == *CommandLineTools* ]]; then
  native="--build-system native"
fi
swift build -c release $native --product engine-eval
exec "$(swift build -c release $native --show-bin-path)/engine-eval" --fixtures "$root/Fixtures" "$@"
```

- [ ] **Step 7: Run the tests**

Run: `chmod +x scripts/eval-gemma.sh && scripts/test-engines.sh`
Expected: 28 tests. 25 pass, and the 3 real-model tests are skipped.

- [ ] **Step 8: Commit**

```bash
git add TranslatorEngines scripts/eval-gemma.sh
git commit -m "Add engine-eval: the fixtures through the real pipeline and Gemma"
```

---

### Task 8: End-to-end check on the real model

Nothing is committed in this task. It checks that the tool works from the repo.

- [ ] **Step 1: Run three fixtures**

Run: `scripts/eval-gemma.sh --model <path to gemma-4-E2B-it.litertlm> --only en-05,hi-08,it-08`

Expected:
- The first run takes a few minutes to do the release build.
- Then it prints a header line (`gemma-4-E2B-it.litertlm  backend=cpu  activation=automatic  prompt=numbers ...`).
- Three result lines starting `en-05  ok`, `hi-08  ok` and `it-08  ok`, each about 1–2 s.
- A summary table whose `All` row reads `3/3` parsed.
- A "Number phrases" section for hi-08 and it-08.

LiteRT-LM also prints its own log lines, prefixed `INFO:`, `I…`, `W…` or `E…`, to stderr. They're noise unless something fails.

- [ ] **Step 2: Run the whole suite once more with the model**

Run: `GEMMA_MODEL=<path to gemma-4-E2B-it.litertlm> scripts/test-engines.sh && scripts/test-core.sh`
Expected: everything passes. The engines run is 28 tests, none skipped.

---

## Done when

- `scripts/test-core.sh` passes, including WAVDecoder's 7 tests.
- `scripts/test-engines.sh` passes 25 tests without the model (3 skipped), and all 28 with `GEMMA_MODEL` set.
- `scripts/eval-gemma.sh --model … --only …` prints per-fixture lines and the summary.
- There is no remote, and the commit messages have no attribution lines.
