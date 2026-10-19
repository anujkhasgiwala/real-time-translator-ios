# TranslatorCore Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Build the `TranslatorCore` Swift package. It contains everything the svc did, plus the web UI's phrase detection, ported 1:1 and tested on the Mac, along with `ArchiveKit` for unpacking the Kokoro model bundle on the phone.

**Architecture:** One SwiftPM package with no UIKit or AVFoundation. The iOS app (built in a later plan) depends on it.
- `TranslatorCore` holds the pure logic: language list, prompts, parser, validator, conversation context, phrase segmenter, sentence splitter and WAV encoder. It also holds an actor-based `TranslationPipeline` that drives the model and voice through two protocols.
- `ArchiveKit` streams `.tar.bz2` extraction using the system libbz2 and a small tar reader.

**Tech Stack:** Swift 6.4 (Swift 6 language mode, strict concurrency), SwiftPM, and Swift Testing (`import Testing`). macOS 14+ / iOS 17+ deployment for the package. The system `libbz2`.

**Spec:** `docs/superpowers/specs/2026-10-18-ios-on-device-translator-design.md` (sections 3, 4, 9).

---

## Ground rules

- **Repo:** `/Users/akhasgiwala/Personal/Projects/translator/real-time-translator-ios`, a local git repo with **no remote**. Never add a remote and never push.
- **Commits:** plain messages with no AI-attribution lines or trailers.
- **Running tests:** always use `scripts/test-core.sh` (created in Task 1). With only the Command Line Tools installed, SwiftPM's default build system fails to start and Swift Testing isn't on the default search paths, so the script adds the right flags. Extra arguments are passed to `swift test`, e.g. `scripts/test-core.sh --filter PromptBuilderTests`.
- **Source of truth for behavior:**
  - `../real-time-translator-svc/translator_svc/prompts.py` and `service.py` (svc logic);
  - `../real-time-translator-ui/src/js/widgets/hello/translator/useTranslatorSession.ts` (phrase detection).

  Port behavior exactly unless a task says otherwise.
- **Text lengths:** wherever the svc used Python's `len()` or slicing on text, use `unicodeScalars` counts, so the thresholds mean the same thing.

## File map

```
real-time-translator-ios/
  scripts/test-core.sh                                   run the package tests (Task 1)
  TranslatorCore/
    Package.swift                                        (Task 1; ArchiveKit targets added in Task 11)
    Sources/TranslatorCore/
      Language.swift            Language enum + Direction                         (Task 1)
      ConversationContext.swift Phrase + per-direction rolling memory              (Task 2)
      PromptBuilder.swift       svc prompts, byte-for-byte                         (Task 3)
      Text.swift                String.trimmed                                     (Task 4)
      TranslationParser.swift   last-labeled-line parser                           (Task 4)
      TranslationValidator.swift ratio + refusal rules                             (Task 5)
      PCM.swift                 RMS loudness                                       (Task 6)
      PhraseSegmenter.swift     web UI phrase detection                            (Task 6)
      SentenceSplitter.swift    svc sentence split + Hindi danda                   (Task 7)
      WAVEncoder.swift          44-byte RIFF header                                (Task 8)
      Protocols.swift           TranslationModel, SpeechSynthesizer, SynthesizedAudio (Task 9)
      TranslationPipeline.swift two-stage actor + events                           (Task 9)
    Sources/CBZip2/             module map for system libbz2                       (Task 11)
    Sources/ArchiveKit/
      BZip2Decompressor.swift   streaming bzip2                                    (Task 11)
      TarExtractor.swift        streaming tar                                      (Task 12)
      ArchiveExtractor.swift    .tar.bz2 file → directory                          (Task 13)
    Tests/TranslatorCoreTests/  one test file per source file + Fakes.swift
    Tests/ArchiveKitTests/      BZip2, Tar and ArchiveExtractor tests + TarBuilder.swift
```

---

### Task 1: Package skeleton, test script, Language

**Files:**
- Create: `scripts/test-core.sh`
- Create: `TranslatorCore/Package.swift`
- Create: `TranslatorCore/Sources/TranslatorCore/Language.swift`
- Test: `TranslatorCore/Tests/TranslatorCoreTests/LanguageTests.swift`

- [ ] **Step 1: Create the test script**

`scripts/test-core.sh`:

```bash
#!/usr/bin/env bash
# Runs the TranslatorCore package tests. Extra arguments go to `swift test`.
#
# With only the Command Line Tools installed (no Xcode), SwiftPM's default build
# system can't start and Swift Testing isn't on the default search paths, so we
# use the native build system and point it at the CLT's Testing framework.
set -euo pipefail
cd "$(dirname "$0")/../TranslatorCore"

if xcode-select -p | grep -q CommandLineTools; then
  frameworks=/Library/Developer/CommandLineTools/Library/Developer/Frameworks
  libs=/Library/Developer/CommandLineTools/Library/Developer/usr/lib
  exec swift test --build-system native \
    -Xswiftc -F -Xswiftc "$frameworks" \
    -Xlinker -F -Xlinker "$frameworks" \
    -Xlinker -rpath -Xlinker "$frameworks" \
    -Xlinker -rpath -Xlinker "$libs" \
    "$@"
fi
exec swift test "$@"
```

Run: `chmod +x scripts/test-core.sh`

- [ ] **Step 2: Create the package manifest**

`TranslatorCore/Package.swift`:

```swift
// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "TranslatorCore",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "TranslatorCore", targets: ["TranslatorCore"]),
    ],
    targets: [
        .target(name: "TranslatorCore"),
        .testTarget(name: "TranslatorCoreTests", dependencies: ["TranslatorCore"]),
    ]
)
```

- [ ] **Step 3: Write the failing test**

`TranslatorCore/Tests/TranslatorCoreTests/LanguageTests.swift`:

```swift
import Testing
@testable import TranslatorCore

@Suite struct LanguageTests {
    @Test func supportsTheServiceLanguagesInOrder() {
        #expect(Language.allCases.map(\.rawValue) == ["English", "Spanish", "Hindi", "French", "Italian"])
    }

    @Test func dialectHintsMatchTheService() {
        #expect(Language.english.dialectHint == "American English")
        #expect(Language.spanish.dialectHint == "Latin American Spanish")
        #expect(Language.hindi.dialectHint == "Hindi")
        #expect(Language.french.dialectHint == "French")
        #expect(Language.italian.dialectHint == "Italian")
    }

    @Test func directionsAreValues() {
        #expect(Direction(source: .english, target: .spanish) == Direction(source: .english, target: .spanish))
        #expect(Direction(source: .english, target: .spanish) != Direction(source: .spanish, target: .english))
    }
}
```

- [ ] **Step 4: Run it and confirm it fails**

Run: `scripts/test-core.sh`
Expected: build failure. Either the `TranslatorCore` target has no sources, or `cannot find 'Language' in scope`.

- [ ] **Step 5: Implement Language**

`TranslatorCore/Sources/TranslatorCore/Language.swift`:

```swift
/// The languages the translator supports. The raw value is the plain English
/// name, used end to end: in the prompts, as the output-line label the parser
/// depends on, and in the UI.
public enum Language: String, CaseIterable, Codable, Sendable, Identifiable {
    case english = "English"
    case spanish = "Spanish"
    case hindi = "Hindi"
    case french = "French"
    case italian = "Italian"

    public var id: String { rawValue }

    /// Regional register used only in the prompt's DIALECT ALIGNMENT directive.
    /// It never becomes a label, so the parser keeps seeing the plain name.
    public var dialectHint: String {
        switch self {
        case .english: "American English"
        case .spanish: "Latin American Spanish"
        case .hindi, .french, .italian: rawValue
        }
    }
}

/// A translation direction: the language the speaker uses and the language
/// they're translated into.
public struct Direction: Hashable, Sendable {
    public let source: Language
    public let target: Language

    public init(source: Language, target: Language) {
        self.source = source
        self.target = target
    }
}
```

- [ ] **Step 6: Run the tests and confirm they pass**

Run: `scripts/test-core.sh`
Expected: `✔ Test run with 3 tests in 1 suite passed`.

- [ ] **Step 7: Commit**

```bash
git add scripts/test-core.sh TranslatorCore/Package.swift TranslatorCore/Sources TranslatorCore/Tests
git commit -m "Add TranslatorCore package with language list"
```

---

### Task 2: ConversationContext

**Files:**
- Create: `TranslatorCore/Sources/TranslatorCore/ConversationContext.swift`
- Test: `TranslatorCore/Tests/TranslatorCoreTests/ConversationContextTests.swift`

- [ ] **Step 1: Write the failing test**

```swift
import Testing
@testable import TranslatorCore

@Suite struct ConversationContextTests {
    let enEs = Direction(source: .english, target: .spanish)
    let esEn = Direction(source: .spanish, target: .english)

    @Test func startsEmpty() {
        #expect(ConversationContext().phrases(for: enEs).isEmpty)
    }

    @Test func defaultSizeMatchesTheService() {
        #expect(ConversationContext().maxPhrases == 10)
    }

    @Test func keepsOnlyTheMostRecentPhrases() {
        var context = ConversationContext(maxPhrases: 10)
        for i in 1...12 {
            context.append(Phrase(sourceText: "s\(i)", targetText: "t\(i)"), for: enEs)
        }
        let phrases = context.phrases(for: enEs)
        #expect(phrases.count == 10)
        #expect(phrases.first == Phrase(sourceText: "s3", targetText: "t3"))
        #expect(phrases.last == Phrase(sourceText: "s12", targetText: "t12"))
    }

    @Test func keepsDirectionsSeparate() {
        var context = ConversationContext()
        context.append(Phrase(sourceText: "Hello", targetText: "Hola"), for: enEs)
        #expect(context.phrases(for: esEn).isEmpty)
        #expect(context.phrases(for: enEs) == [Phrase(sourceText: "Hello", targetText: "Hola")])
    }

    @Test func removeAllForgetsEverything() {
        var context = ConversationContext()
        context.append(Phrase(sourceText: "Hello", targetText: "Hola"), for: enEs)
        context.removeAll()
        #expect(context.phrases(for: enEs).isEmpty)
    }
}
```

- [ ] **Step 2: Run it and confirm it fails**

Run: `scripts/test-core.sh --filter ConversationContextTests`
Expected: compile error `cannot find 'ConversationContext' in scope`.

- [ ] **Step 3: Implement**

```swift
/// One remembered exchange, fed back to the model as context for later phrases.
public struct Phrase: Equatable, Sendable {
    public let sourceText: String
    public let targetText: String

    public init(sourceText: String, targetText: String) {
        self.sourceText = sourceText
        self.targetText = targetText
    }
}

/// Rolling conversation memory, kept separately per direction so that
/// English→Spanish and Spanish→English never mix. This matches the svc's
/// per-direction deques. It lives for one session: the app creates a fresh one
/// on every Start.
public struct ConversationContext: Sendable {
    public let maxPhrases: Int
    private var storage: [Direction: [Phrase]] = [:]

    public init(maxPhrases: Int = 10) {
        self.maxPhrases = maxPhrases
    }

    public func phrases(for direction: Direction) -> [Phrase] {
        storage[direction] ?? []
    }

    /// Appends a phrase, evicting the oldest beyond `maxPhrases`.
    public mutating func append(_ phrase: Phrase, for direction: Direction) {
        var phrases = storage[direction] ?? []
        phrases.append(phrase)
        if phrases.count > maxPhrases {
            phrases.removeFirst(phrases.count - maxPhrases)
        }
        storage[direction] = phrases
    }

    public mutating func removeAll() {
        storage.removeAll()
    }
}
```

- [ ] **Step 4: Run the tests and confirm they pass**

Run: `scripts/test-core.sh --filter ConversationContextTests`
Expected: 5 tests pass.

- [ ] **Step 5: Commit**

```bash
git add TranslatorCore
git commit -m "Add per-direction conversation context"
```

---

### Task 3: PromptBuilder

The expected strings below were printed from the svc's Python `PromptBuilder`. They are the golden values, so don't edit them to make a test pass.

**Files:**
- Create: `TranslatorCore/Sources/TranslatorCore/PromptBuilder.swift`
- Test: `TranslatorCore/Tests/TranslatorCoreTests/PromptBuilderTests.swift`

- [ ] **Step 1: Write the failing test**

```swift
import Testing
@testable import TranslatorCore

@Suite struct PromptBuilderTests {
    let enEs = Direction(source: .english, target: .spanish)
    let esEn = Direction(source: .spanish, target: .english)

    // Golden values printed from real-time-translator-svc/translator_svc/prompts.py.
    static let systemEnEs = "You are an expert real-time polyglot interpreter. Your goal is to provide a seamless bridge between English and Spanish speakers.\n\nCore Directives:\n1. DIALECT ALIGNMENT: Use the most common, natural, and contemporary spoken forms of Latin American Spanish. Prioritize modern social idioms and conversational greetings over formal academic or textbook translations.\n2. TONE PARITY: Match the speaker's level of familiarity. If the source is casual, the translation must be casual.\n3. NO METADATA: Do not include internal thoughts, apologies, or explanations in the final output.\n\nStrict Output Format (Exactly two lines):\nEnglish: <verbatim transcript of the audio>\nSpanish: <natural, idiomatic translation>"
    static let systemEsEn = "You are an expert real-time polyglot interpreter. Your goal is to provide a seamless bridge between Spanish and English speakers.\n\nCore Directives:\n1. DIALECT ALIGNMENT: Use the most common, natural, and contemporary spoken forms of American English. Prioritize modern social idioms and conversational greetings over formal academic or textbook translations.\n2. TONE PARITY: Match the speaker's level of familiarity. If the source is casual, the translation must be casual.\n3. NO METADATA: Do not include internal thoughts, apologies, or explanations in the final output.\n\nStrict Output Format (Exactly two lines):\nSpanish: <verbatim transcript of the audio>\nEnglish: <natural, idiomatic translation>"
    static let userEnEsNoContext = "Interpret this English audio into Spanish using the required two-line format. Previous Context: None"

    @Test func systemPromptMatchesTheService() {
        #expect(PromptBuilder().build(context: [], direction: enEs).system == Self.systemEnEs)
        #expect(PromptBuilder().build(context: [], direction: esEn).system == Self.systemEsEn)
    }

    @Test func userPromptWithoutContextSaysNone() {
        #expect(PromptBuilder().build(context: [], direction: enEs).user == Self.userEnEsNoContext)
    }

    @Test func userPromptIncludesContextAndTruncatesLongText() {
        let context = [
            Phrase(sourceText: "Hola", targetText: "Hello"),
            Phrase(sourceText: String(repeating: "a", count: 205), targetText: "Fine"),
        ]
        let user = PromptBuilder().build(context: context, direction: esEn).user
        let expected = "Interpret this Spanish audio into English using the required two-line format. Previous Context: Spanish: Hola English: Hello Spanish: "
            + String(repeating: "a", count: 200) + "... English: Fine"
        #expect(user == expected)
    }

    @Test func dialectHintSteersRegisterWithoutChangingTheLabel() {
        let system = PromptBuilder().build(context: [], direction: enEs).system
        #expect(system.contains("Latin American Spanish"))
        #expect(system.contains("Spanish: <"))
        #expect(!system.contains("Latin American Spanish: <"))
    }

    @Test func languagesWithoutAHintUseTheirPlainName() {
        let system = PromptBuilder().build(context: [], direction: Direction(source: .english, target: .hindi)).system
        #expect(system.contains("spoken forms of Hindi."))
    }

    @Test func truncationCountsUnicodeScalarsLikePython() {
        let builder = PromptBuilder(truncateChars: 3)
        #expect(builder.truncate("éàü") == "éàü")
        #expect(builder.truncate("éàüö") == "éàü...")
    }
}
```

- [ ] **Step 2: Run it and confirm it fails**

Run: `scripts/test-core.sh --filter PromptBuilderTests`
Expected: compile error `cannot find 'PromptBuilder' in scope`.

- [ ] **Step 3: Implement**

`TranslatorCore/Sources/TranslatorCore/PromptBuilder.swift`:

```swift
/// Builds the (system, user) prompt pair for one phrase. A 1:1 port of the svc's
/// PromptBuilder. The output format it asks for (a transcript line, then a
/// "<Target>: <translation>" line) is what TranslationParser depends on, so keep
/// the two in sync.
public struct PromptBuilder: Sendable {
    /// Each context text is cut to this many characters, counted in Unicode
    /// scalars like Python's len().
    public var truncateChars: Int

    public init(truncateChars: Int = 200) {
        self.truncateChars = truncateChars
    }

    public func build(context: [Phrase], direction: Direction) -> (system: String, user: String) {
        (systemPrompt(direction), userPrompt(context: context, direction: direction))
    }

    func systemPrompt(_ direction: Direction) -> String {
        let source = direction.source.rawValue
        let target = direction.target.rawValue
        return "You are an expert real-time polyglot interpreter. Your goal is to "
            + "provide a seamless bridge between \(source) and \(target) speakers."
            + "\n\n"
            + "Core Directives:\n"
            + "1. DIALECT ALIGNMENT: Use the most common, natural, and contemporary "
            + "spoken forms of \(direction.target.dialectHint). Prioritize modern social idioms and "
            + "conversational greetings over formal academic or textbook translations.\n"
            + "2. TONE PARITY: Match the speaker's level of familiarity. If the source is "
            + "casual, the translation must be casual.\n"
            + "3. NO METADATA: Do not include internal thoughts, apologies, or explanations "
            + "in the final output.\n"
            + "\n"
            + "Strict Output Format (Exactly two lines):\n"
            + "\(source): <verbatim transcript of the audio>\n"
            + "\(target): <natural, idiomatic translation>"
    }

    func userPrompt(context: [Phrase], direction: Direction) -> String {
        let source = direction.source.rawValue
        let target = direction.target.rawValue
        var lines: [String] = []
        for phrase in context {
            lines.append("\(source): \(truncate(phrase.sourceText))")
            lines.append("\(target): \(truncate(phrase.targetText))")
        }
        let contextText = lines.isEmpty ? "None" : lines.joined(separator: " ")
        return "Interpret this \(source) audio into \(target) using the required two-line format. "
            + "Previous Context: \(contextText)"
    }

    func truncate(_ text: String) -> String {
        let scalars = text.unicodeScalars
        guard scalars.count > truncateChars else { return text }
        return String(String.UnicodeScalarView(scalars.prefix(truncateChars))) + "..."
    }
}
```

- [ ] **Step 4: Run the tests and confirm they pass**

Run: `scripts/test-core.sh --filter PromptBuilderTests`
Expected: 6 tests pass. If the golden comparisons fail, diff the strings character by character. The fix is always in `PromptBuilder.swift`, never in the golden values.

- [ ] **Step 5: Commit**

```bash
git add TranslatorCore
git commit -m "Port the svc prompt builder with golden tests"
```

---

### Task 4: TranslationParser

**Files:**
- Create: `TranslatorCore/Sources/TranslatorCore/Text.swift`
- Create: `TranslatorCore/Sources/TranslatorCore/TranslationParser.swift`
- Test: `TranslatorCore/Tests/TranslatorCoreTests/TranslationParserTests.swift`

- [ ] **Step 1: Write the failing test**

```swift
import Testing
@testable import TranslatorCore

@Suite struct TranslationParserTests {
    @Test func parsesTheTwoLineFormat() throws {
        let parsed = try TranslationParser.parse("English: Nice to meet you\nSpanish: Mucho gusto")
        #expect(parsed == ParsedTranslation(source: "Nice to meet you", target: "Mucho gusto"))
    }

    @Test func roundTripsWithThePromptFormat() throws {
        let system = PromptBuilder().build(context: [], direction: Direction(source: .english, target: .spanish)).system
        #expect(system.contains("English: <") && system.contains("Spanish: <"))
        let parsed = try TranslationParser.parse("English: Nice to meet you\nSpanish: Mucho gusto")
        #expect(parsed.source == "Nice to meet you")
        #expect(parsed.target == "Mucho gusto")
    }

    @Test func acceptsABareSourceLine() throws {
        let parsed = try TranslationParser.parse("Nice to meet you\nSpanish: Mucho gusto")
        #expect(parsed == ParsedTranslation(source: "Nice to meet you", target: "Mucho gusto"))
    }

    @Test func acceptsQualifiedLabels() throws {
        let parsed = try TranslationParser.parse("English (US): Hi there\nSpanish: Hola")
        #expect(parsed == ParsedTranslation(source: "Hi there", target: "Hola"))
    }

    @Test func joinsAMultiLineTranscript() throws {
        let parsed = try TranslationParser.parse("Hello there.\nHow are you?\nSpanish: Hola. ¿Cómo estás?")
        #expect(parsed == ParsedTranslation(source: "Hello there. How are you?", target: "Hola. ¿Cómo estás?"))
    }

    @Test func ignoresBlankLinesAndSurroundingWhitespace() throws {
        let parsed = try TranslationParser.parse("\n\n  English:  Hi  \n\nSpanish:   Hola \n")
        #expect(parsed == ParsedTranslation(source: "Hi", target: "Hola"))
    }

    @Test func handlesNonLatinTargets() throws {
        let parsed = try TranslationParser.parse("English: Thank you\nHindi: धन्यवाद")
        #expect(parsed == ParsedTranslation(source: "Thank you", target: "धन्यवाद"))
    }

    @Test func emptyOutputIsAnError() {
        #expect(throws: TranslationParseError.emptyOutput) { try TranslationParser.parse("") }
        #expect(throws: TranslationParseError.emptyOutput) { try TranslationParser.parse("  \n \n") }
    }

    @Test func outputWithoutALabelIsAnError() {
        #expect(throws: TranslationParseError.noLabeledLine) { try TranslationParser.parse("just some words") }
    }

    @Test func anEmptyLastLabelIsAnError() {
        #expect(throws: TranslationParseError.noLabeledLine) { try TranslationParser.parse("English: Hi\nSpanish:") }
    }

    @Test func aTranslationWithoutTranscriptIsAnError() {
        #expect(throws: TranslationParseError.emptySource) { try TranslationParser.parse("Spanish: Hola") }
    }
}
```

- [ ] **Step 2: Run it and confirm it fails**

Run: `scripts/test-core.sh --filter TranslationParserTests`
Expected: compile error `cannot find 'TranslationParser' in scope`.

- [ ] **Step 3: Implement**

`TranslatorCore/Sources/TranslatorCore/Text.swift`:

```swift
import Foundation

extension String {
    /// The string without leading or trailing whitespace and newlines (Python's strip()).
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
```

`TranslatorCore/Sources/TranslatorCore/TranslationParser.swift`:

```swift
public struct ParsedTranslation: Equatable, Sendable {
    public let source: String
    public let target: String

    public init(source: String, target: String) {
        self.source = source
        self.target = target
    }
}

public enum TranslationParseError: Error, Equatable {
    case emptyOutput
    case noLabeledLine
    case emptySource
}

/// Splits Gemma's answer into transcript and translation. A 1:1 port of the
/// svc's TranslationParser: the last labeled line ("Spanish: ...") is the
/// translation, and everything before it is the transcript, with an optional
/// label stripped. Gemma sometimes labels the source line and sometimes leaves
/// it bare.
public enum TranslationParser {
    public static func parse(_ raw: String) throws -> ParsedTranslation {
        let lines = raw.split(whereSeparator: \.isNewline)
            .map(String.init)
            .filter { !$0.trimmed.isEmpty }
        guard !lines.isEmpty else { throw TranslationParseError.emptyOutput }

        var lastLabelIndex: Int?
        var lastLabelValue = ""
        for (index, line) in lines.enumerated() {
            if let value = labeledValue(line) {
                lastLabelIndex = index
                lastLabelValue = value
            }
        }
        guard let labelIndex = lastLabelIndex, !lastLabelValue.isEmpty else {
            throw TranslationParseError.noLabeledLine
        }

        let joinedSource = lines[..<labelIndex].map(\.trimmed).joined(separator: " ").trimmed
        let source = labeledValue(joinedSource) ?? joinedSource
        guard !source.isEmpty else { throw TranslationParseError.emptySource }
        return ParsedTranslation(source: source, target: lastLabelValue)
    }

    /// The trimmed value after a "Label:" prefix, or nil if the line has no label.
    /// Same pattern as the svc: `^\s*([A-Za-z][A-Za-z\s.()]*?)\s*:\s*(.*)$`. The
    /// punctuation in the label class tolerates qualified labels like "English (US):".
    static func labeledValue(_ line: String) -> String? {
        guard let match = line.wholeMatch(of: #/\s*([A-Za-z][A-Za-z\s.()]*?)\s*:\s*(.*)/#) else {
            return nil
        }
        return String(match.output.2).trimmed
    }
}
```

- [ ] **Step 4: Run the tests and confirm they pass**

Run: `scripts/test-core.sh --filter TranslationParserTests`
Expected: 11 tests pass.

- [ ] **Step 5: Commit**

```bash
git add TranslatorCore
git commit -m "Port the svc translation parser"
```

---

### Task 5: TranslationValidator

**Files:**
- Create: `TranslatorCore/Sources/TranslatorCore/TranslationValidator.swift`
- Test: `TranslatorCore/Tests/TranslatorCoreTests/TranslationValidatorTests.swift`

- [ ] **Step 1: Write the failing test**

```swift
import Testing
@testable import TranslatorCore

@Suite struct TranslationValidatorTests {
    let validator = TranslationValidator()

    @Test func acceptsANormalTranslation() {
        #expect(validator.isValid(source: "Nice to meet you", target: "Mucho gusto"))
    }

    @Test func rejectsEmptySides() {
        #expect(!validator.isValid(source: "", target: "Hola"))
        #expect(!validator.isValid(source: "Hello", target: "   "))
    }

    @Test func rejectsLengthRatiosOutsideTheServiceBounds() {
        #expect(!validator.isValid(source: String(repeating: "x", count: 20), target: "a"))   // 0.05
        #expect(!validator.isValid(source: "Hi", target: "Hola amigo mío"))                     // 7.0
    }

    @Test func boundsAreInclusive() {
        #expect(validator.isValid(source: String(repeating: "x", count: 10), target: "abc"))  // 0.3
        #expect(validator.isValid(source: "ab", target: "abcdefgh"))                           // 4.0
    }

    @Test func rejectsRefusalsCaseInsensitively() {
        #expect(!validator.isValid(source: "Translate this sentence", target: "I cannot translate that"))
        #expect(!validator.isValid(source: "Translate this sentence", target: "AS AN AI I won't"))
        #expect(!validator.isValid(source: "Translate this sentence", target: "No puedo hacer eso"))
        #expect(!validator.isValid(source: "Translate this sentence", target: "Sorry, I can't translate it"))
    }

    @Test func measuresLengthInUnicodeScalars() {
        // 3 scalars vs 10 scalars = 0.3, at the inclusive bound.
        #expect(validator.isValid(source: String(repeating: "é", count: 10), target: "ñañ"))
    }
}
```

- [ ] **Step 2: Run it and confirm it fails**

Run: `scripts/test-core.sh --filter TranslationValidatorTests`
Expected: compile error `cannot find 'TranslationValidator' in scope`.

- [ ] **Step 3: Implement**

```swift
/// Decides whether a translation is trustworthy enough to remember as context.
/// Same rules as the svc:
/// - both sides are non-empty;
/// - the target/source length ratio is within 0.3...4.0;
/// - the target contains no refusal phrases.
/// Failing translations are still shown and spoken; they just aren't remembered.
public struct TranslationValidator: Sendable {
    public var minRatio: Double
    public var maxRatio: Double
    public var refusalPatterns: [String]

    public init(
        minRatio: Double = 0.3,
        maxRatio: Double = 4.0,
        refusalPatterns: [String] = ["i cannot", "i can't translate", "as an ai", "no puedo"]
    ) {
        self.minRatio = minRatio
        self.maxRatio = maxRatio
        self.refusalPatterns = refusalPatterns.map { $0.lowercased() }
    }

    public func isValid(source: String, target: String) -> Bool {
        let source = source.trimmed
        let target = target.trimmed
        guard !source.isEmpty, !target.isEmpty else { return false }
        // Unicode scalars, like Python's len(), so the thresholds mean the same thing.
        let ratio = Double(target.unicodeScalars.count) / Double(max(source.unicodeScalars.count, 1))
        guard ratio >= minRatio, ratio <= maxRatio else { return false }
        let lowered = target.lowercased()
        return !refusalPatterns.contains { lowered.contains($0) }
    }
}
```

- [ ] **Step 4: Run the tests and confirm they pass**

Run: `scripts/test-core.sh --filter TranslationValidatorTests`
Expected: 6 tests pass.

- [ ] **Step 5: Commit**

```bash
git add TranslatorCore
git commit -m "Port the svc translation validator"
```

---

### Task 6: PCM loudness and PhraseSegmenter

**Files:**
- Create: `TranslatorCore/Sources/TranslatorCore/PCM.swift`
- Create: `TranslatorCore/Sources/TranslatorCore/PhraseSegmenter.swift`
- Test: `TranslatorCore/Tests/TranslatorCoreTests/PCMTests.swift`
- Test: `TranslatorCore/Tests/TranslatorCoreTests/PhraseSegmenterTests.swift`

- [ ] **Step 1: Write the failing tests**

`PCMTests.swift`:

```swift
import Testing
@testable import TranslatorCore

@Suite struct PCMTests {
    @Test func silenceAndEmptyInputAreZero() {
        #expect(PCM.rms([Int16](repeating: 0, count: 100)) == 0)
        #expect(PCM.rms([Int16]()) == 0)
    }

    @Test func isNormalizedToFullScale() {
        #expect(PCM.rms([Int16](repeating: -32768, count: 10)) == 1.0)
        #expect(abs(PCM.rms([Int16](repeating: 16384, count: 10)) - 0.5) < 1e-9)
    }

    @Test func handlesAlternatingSignals() {
        #expect(abs(PCM.rms([3277, -3277, 3277, -3277]) - 0.1) < 1e-4)
    }
}
```

`PhraseSegmenterTests.swift`:

```swift
import Testing
@testable import TranslatorCore

/// 100 ms chunks at 16 kHz, like the app's capture converter produces.
private let chunkSize = 1600
/// Constant amplitude with RMS ≈ 0.1, comfortably above the 0.01 threshold.
private let loud: Int16 = 3277

private func tone(_ amplitude: Int16, ms: Int) -> [[Int16]] {
    Array(repeating: Array(repeating: amplitude, count: chunkSize), count: ms / 100)
}

private func feed(_ segmenter: inout PhraseSegmenter, _ chunks: [[Int16]]) -> [[Int16]] {
    chunks.compactMap { segmenter.process($0) }
}

@Suite struct PhraseSegmenterTests {
    @Test func defaultsMatchTheWebUI() {
        let configuration = PhraseSegmenter.Configuration()
        #expect(configuration.sampleRate == 16_000)
        #expect(configuration.silenceThreshold == 0.01)
        #expect(configuration.silenceHangMs == 400)
        #expect(configuration.maxPhraseMs == 8_000)
    }

    @Test func leadingSilenceIsIgnored() {
        var segmenter = PhraseSegmenter()
        #expect(feed(&segmenter, tone(0, ms: 1000)).isEmpty)
        #expect(!segmenter.isCapturing)
    }

    @Test func fourHundredMillisecondsOfSilenceEndsAPhrase() {
        var segmenter = PhraseSegmenter()
        #expect(feed(&segmenter, tone(loud, ms: 500) + tone(0, ms: 300)).isEmpty)
        #expect(segmenter.isCapturing)
        let phrases = feed(&segmenter, tone(0, ms: 100))
        #expect(phrases.count == 1)
        #expect(phrases.first?.count == 9 * chunkSize)   // 500 ms of speech + 400 ms of trailing silence
        #expect(!segmenter.isCapturing)
    }

    @Test func speechResumingBeforeTheHangStaysOnePhrase() {
        var segmenter = PhraseSegmenter()
        let phrases = feed(
            &segmenter,
            tone(loud, ms: 300) + tone(0, ms: 300) + tone(loud, ms: 300) + tone(0, ms: 400)
        )
        #expect(phrases.count == 1)
        #expect(phrases.first?.count == 13 * chunkSize)
    }

    @Test func eightSecondsOfUnbrokenSpeechIsCut() {
        var segmenter = PhraseSegmenter()
        let phrases = feed(&segmenter, tone(loud, ms: 8000))
        #expect(phrases.count == 1)
        #expect(phrases.first?.count == 80 * chunkSize)
        // Speech that keeps going starts a new phrase.
        #expect(feed(&segmenter, tone(loud, ms: 100)).isEmpty)
        #expect(segmenter.isCapturing)
    }

    @Test func aQuietPhraseIsDropped() {
        var segmenter = PhraseSegmenter()
        // One chunk just above the threshold (≈0.011), then the hang: overall RMS ≈ 0.005.
        #expect(feed(&segmenter, tone(361, ms: 100) + tone(0, ms: 400)).isEmpty)
        #expect(!segmenter.isCapturing)
    }

    @Test func flushEndsThePhraseInProgress() {
        var segmenter = PhraseSegmenter()
        _ = feed(&segmenter, tone(loud, ms: 300))
        #expect(segmenter.flush()?.count == 3 * chunkSize)
        #expect(segmenter.flush() == nil)
        #expect(!segmenter.isCapturing)
    }

    @Test func resetDropsThePhraseInProgress() {
        var segmenter = PhraseSegmenter()
        _ = feed(&segmenter, tone(loud, ms: 300))
        segmenter.reset()
        #expect(segmenter.flush() == nil)
    }

    @Test func thresholdIsConfigurable() {
        var segmenter = PhraseSegmenter(configuration: .init(silenceThreshold: 0.2))
        #expect(feed(&segmenter, tone(loud, ms: 500) + tone(0, ms: 400)).isEmpty)
        #expect(!segmenter.isCapturing)
    }
}
```

- [ ] **Step 2: Run them and confirm they fail**

Run: `scripts/test-core.sh --filter "PCMTests|PhraseSegmenterTests"`
Expected: compile errors `cannot find 'PCM' in scope` / `cannot find 'PhraseSegmenter' in scope`.

- [ ] **Step 3: Implement PCM**

```swift
public enum PCM {
    /// Root-mean-square loudness of 16-bit PCM, normalized so 1.0 is full scale.
    /// Same formula as the web UI's computeRms.
    public static func rms(_ samples: some Collection<Int16>) -> Double {
        guard !samples.isEmpty else { return 0 }
        var sumSquares = 0.0
        for sample in samples {
            let normalized = Double(sample) / 32768
            sumSquares += normalized * normalized
        }
        return (sumSquares / Double(samples.count)).squareRoot()
    }
}
```

- [ ] **Step 4: Implement PhraseSegmenter**

```swift
/// Voice-activity phrase detection, ported from the web UI's handleChunk and
/// enqueuePhrase:
/// - a chunk at or above the loudness threshold is speech and starts or extends a phrase;
/// - leading silence is ignored, and trailing silence is kept so endings aren't clipped;
/// - 400 ms of silence after speech ends the phrase, and 8 s of audio cuts it;
/// - a finished phrase that's quiet overall is dropped, so the model never gets pure noise.
public struct PhraseSegmenter: Sendable {
    public struct Configuration: Sendable, Equatable {
        public var sampleRate: Int
        public var silenceThreshold: Double
        public var silenceHangMs: Int
        public var maxPhraseMs: Int

        public init(
            sampleRate: Int = 16_000,
            silenceThreshold: Double = 0.01,
            silenceHangMs: Int = 400,
            maxPhraseMs: Int = 8_000
        ) {
            self.sampleRate = sampleRate
            self.silenceThreshold = silenceThreshold
            self.silenceHangMs = silenceHangMs
            self.maxPhraseMs = maxPhraseMs
        }
    }

    public var configuration: Configuration
    private var current: [Int16] = []
    private var inSpeech = false
    private var silenceMs = 0
    private var phraseMs = 0

    public init(configuration: Configuration = .init()) {
        self.configuration = configuration
    }

    /// True while a phrase is being captured.
    public var isCapturing: Bool { inSpeech }

    /// Feeds one chunk (normally 100 ms). Returns a finished phrase, or nil.
    public mutating func process(_ chunk: [Int16]) -> [Int16]? {
        guard !chunk.isEmpty else { return nil }
        let chunkMs = chunk.count * 1000 / configuration.sampleRate

        if PCM.rms(chunk) >= configuration.silenceThreshold {
            inSpeech = true
            silenceMs = 0
            current.append(contentsOf: chunk)
            phraseMs += chunkMs
            // A pauseless monologue never reaches the silence boundary, so cap it to bound latency.
            return phraseMs >= configuration.maxPhraseMs ? takePhrase() : nil
        }

        guard inSpeech else { return nil }

        current.append(contentsOf: chunk)
        phraseMs += chunkMs
        silenceMs += chunkMs
        return silenceMs >= configuration.silenceHangMs ? takePhrase() : nil
    }

    /// Ends the phrase in progress now, for example because playback is about to start.
    public mutating func flush() -> [Int16]? {
        current.isEmpty ? nil : takePhrase()
    }

    /// Drops the phrase in progress.
    public mutating func reset() {
        current = []
        inSpeech = false
        silenceMs = 0
        phraseMs = 0
    }

    private mutating func takePhrase() -> [Int16]? {
        let phrase = current
        reset()
        guard !phrase.isEmpty, PCM.rms(phrase) >= configuration.silenceThreshold else { return nil }
        return phrase
    }
}
```

- [ ] **Step 5: Run the tests and confirm they pass**

Run: `scripts/test-core.sh --filter "PCMTests|PhraseSegmenterTests"`
Expected: 12 tests pass.

- [ ] **Step 6: Commit**

```bash
git add TranslatorCore
git commit -m "Port the web UI phrase segmenter"
```

---

### Task 7: SentenceSplitter

The svc splits on `(?<=[.!?])\s+`. Swift's Regex lookbehind support depends on the OS runtime, so this is a hand-written scan with the same behavior, plus the Hindi danda `।` as a terminator.

**Files:**
- Create: `TranslatorCore/Sources/TranslatorCore/SentenceSplitter.swift`
- Test: `TranslatorCore/Tests/TranslatorCoreTests/SentenceSplitterTests.swift`

- [ ] **Step 1: Write the failing test**

```swift
import Testing
@testable import TranslatorCore

@Suite struct SentenceSplitterTests {
    @Test func splitsAfterTerminatorsFollowedByWhitespace() {
        #expect(SentenceSplitter.split("uno. dos. tres.") == ["uno.", "dos.", "tres."])
        #expect(SentenceSplitter.split("Hola! ¿Cómo estás? Bien.") == ["Hola!", "¿Cómo estás?", "Bien."])
    }

    @Test func keepsTextWithoutTerminatorsWhole() {
        #expect(SentenceSplitter.split("hola amigo") == ["hola amigo"])
    }

    @Test func collapsesWhitespaceRunsAtBoundaries() {
        #expect(SentenceSplitter.split("One.  \n Two.") == ["One.", "Two."])
    }

    @Test func doesNotSplitInsideNumbers() {
        #expect(SentenceSplitter.split("3.5 apples. Yes") == ["3.5 apples.", "Yes"])
    }

    @Test func splitsOnTheHindiDanda() {
        #expect(SentenceSplitter.split("नमस्ते। आप कैसे हैं?") == ["नमस्ते।", "आप कैसे हैं?"])
    }

    @Test func trimsAndDropsEmptyPieces() {
        #expect(SentenceSplitter.split("  Hi.  ") == ["Hi."])
        #expect(SentenceSplitter.split("   ").isEmpty)
        #expect(SentenceSplitter.split("").isEmpty)
    }
}
```

- [ ] **Step 2: Run it and confirm it fails**

Run: `scripts/test-core.sh --filter SentenceSplitterTests`
Expected: compile error `cannot find 'SentenceSplitter' in scope`.

- [ ] **Step 3: Implement**

```swift
/// Splits a translation into sentences so speech can start after the first one.
/// Same rule as the svc's `(?<=[.!?])\s+`: break at a whitespace run that
/// follows a terminator. The Hindi danda (।) is added as a terminator.
public enum SentenceSplitter {
    static let terminators: Set<Character> = [".", "!", "?", "।"]

    public static func split(_ text: String) -> [String] {
        var pieces: [String] = []
        var current = ""
        var previous: Character?
        var inBoundary = false

        for character in text {
            if character.isWhitespace {
                if inBoundary { continue }
                if let previous, terminators.contains(previous) {
                    pieces.append(current)
                    current = ""
                    inBoundary = true
                    continue
                }
            } else {
                inBoundary = false
            }
            current.append(character)
            previous = character
        }
        pieces.append(current)
        return pieces.map(\.trimmed).filter { !$0.isEmpty }
    }
}
```

- [ ] **Step 4: Run the tests and confirm they pass**

Run: `scripts/test-core.sh --filter SentenceSplitterTests`
Expected: 6 tests pass.

- [ ] **Step 5: Commit**

```bash
git add TranslatorCore
git commit -m "Add sentence splitter matching the svc rule"
```

---

### Task 8: WAVEncoder

**Files:**
- Create: `TranslatorCore/Sources/TranslatorCore/WAVEncoder.swift`
- Test: `TranslatorCore/Tests/TranslatorCoreTests/WAVEncoderTests.swift`

- [ ] **Step 1: Write the failing test**

```swift
import Foundation
import Testing
@testable import TranslatorCore

@Suite struct WAVEncoderTests {
    @Test func headerMatchesTheWebEncoder() {
        let wav = WAVEncoder.encode([1, -2], sampleRate: 16_000)
        let expected: [UInt8] = [
            0x52, 0x49, 0x46, 0x46, 0x28, 0x00, 0x00, 0x00, 0x57, 0x41, 0x56, 0x45,  // RIFF, 40, WAVE
            0x66, 0x6D, 0x74, 0x20, 0x10, 0x00, 0x00, 0x00, 0x01, 0x00, 0x01, 0x00,  // fmt , 16, PCM, mono
            0x80, 0x3E, 0x00, 0x00, 0x00, 0x7D, 0x00, 0x00, 0x02, 0x00, 0x10, 0x00,  // 16000 Hz, 32000 B/s, 2, 16 bit
            0x64, 0x61, 0x74, 0x61, 0x04, 0x00, 0x00, 0x00, 0x01, 0x00, 0xFE, 0xFF,  // data, 4, samples
        ]
        #expect([UInt8](wav) == expected)
    }

    @Test func sizeIsHeaderPlusTwoBytesPerSample() {
        #expect(WAVEncoder.encode([Int16](repeating: 0, count: 16_000), sampleRate: 16_000).count == 44 + 32_000)
    }
}
```

- [ ] **Step 2: Run it and confirm it fails**

Run: `scripts/test-core.sh --filter WAVEncoderTests`
Expected: compile error `cannot find 'WAVEncoder' in scope`.

- [ ] **Step 3: Implement**

```swift
import Foundation

/// Wraps 16-bit mono PCM in a 44-byte RIFF/WAVE header, the same layout as the
/// web UI's wavEncoder.
public enum WAVEncoder {
    public static func encode(_ samples: [Int16], sampleRate: Int) -> Data {
        let dataSize = samples.count * 2
        var data = Data(capacity: 44 + dataSize)
        data.append(contentsOf: Array("RIFF".utf8))
        data.appendLittleEndian(UInt32(36 + dataSize))
        data.append(contentsOf: Array("WAVE".utf8))
        data.append(contentsOf: Array("fmt ".utf8))
        data.appendLittleEndian(UInt32(16))              // fmt chunk size
        data.appendLittleEndian(UInt16(1))               // PCM
        data.appendLittleEndian(UInt16(1))               // mono
        data.appendLittleEndian(UInt32(sampleRate))
        data.appendLittleEndian(UInt32(sampleRate * 2))  // byte rate
        data.appendLittleEndian(UInt16(2))               // block align
        data.appendLittleEndian(UInt16(16))              // bits per sample
        data.append(contentsOf: Array("data".utf8))
        data.appendLittleEndian(UInt32(dataSize))
        // Apple platforms are little-endian, so the samples can be copied as-is.
        samples.withUnsafeBytes { data.append(contentsOf: $0) }
        return data
    }
}

extension Data {
    mutating func appendLittleEndian<T: FixedWidthInteger>(_ value: T) {
        withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) }
    }
}
```

- [ ] **Step 4: Run the tests and confirm they pass**

Run: `scripts/test-core.sh --filter WAVEncoderTests`
Expected: 2 tests pass.

- [ ] **Step 5: Commit**

```bash
git add TranslatorCore
git commit -m "Add WAV encoder matching the web UI"
```

---

### Task 9: Engine protocols and TranslationPipeline

The pipeline is the svc's `TranslationService` rewritten as two stages on the phone:
- **Stage 1** handles one phrase at a time. It builds the prompts, streams from the model, parses, validates and remembers.
- **Stage 2** synthesizes translations sentence by sentence, in order.

Stage 1 can start the next phrase while stage 2 is still busy. Everything is reported through `events`.

**Files:**
- Create: `TranslatorCore/Sources/TranslatorCore/Protocols.swift`
- Create: `TranslatorCore/Sources/TranslatorCore/TranslationPipeline.swift`
- Test: `TranslatorCore/Tests/TranslatorCoreTests/Fakes.swift`
- Test: `TranslatorCore/Tests/TranslatorCoreTests/TranslationPipelineTests.swift`

- [ ] **Step 1: Write the test fakes**

`Fakes.swift`:

```swift
import Foundation
@testable import TranslatorCore

/// Scripted TranslationModel. `respond(callIndex)` returns the model's whole
/// answer, which is streamed back in 3-character pieces like the svc's FakeLLMClient.
final class FakeModel: TranslationModel, @unchecked Sendable {
    struct Call: Sendable {
        let wav: Data
        let system: String
        let user: String
    }

    private let lock = NSLock()
    private var recordedCalls: [Call] = []
    private let respond: @Sendable (Int) async throws -> String

    init(respond: @escaping @Sendable (Int) async throws -> String) {
        self.respond = respond
    }

    convenience init(answers: [String]) {
        self.init { index in answers[min(index, answers.count - 1)] }
    }

    var calls: [Call] { lock.withLock { recordedCalls } }

    func translate(audioWAV: Data, systemPrompt: String, userPrompt: String) -> AsyncThrowingStream<String, Error> {
        let index = lock.withLock {
            recordedCalls.append(Call(wav: audioWAV, system: systemPrompt, user: userPrompt))
            return recordedCalls.count - 1
        }
        let respond = self.respond
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    var rest = Substring(try await respond(index))
                    while !rest.isEmpty {
                        continuation.yield(String(rest.prefix(3)))
                        rest = rest.dropFirst(3)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

/// Scripted SpeechSynthesizer that records the sentences it was asked to speak.
final class FakeVoice: SpeechSynthesizer, @unchecked Sendable {
    private let lock = NSLock()
    private var recordedSentences: [String] = []
    private let behavior: @Sendable (String, Int) async throws -> SynthesizedAudio

    init(behavior: @escaping @Sendable (String, Int) async throws -> SynthesizedAudio = { _, _ in
        SynthesizedAudio(samples: [0], sampleRate: 24_000)
    }) {
        self.behavior = behavior
    }

    var spoken: [String] { lock.withLock { recordedSentences } }

    func synthesize(_ text: String, language: Language) async throws -> SynthesizedAudio {
        let index = lock.withLock {
            recordedSentences.append(text)
            return recordedSentences.count - 1
        }
        return try await behavior(text, index)
    }
}

/// A latch that tests use to hold a fake in the middle of a call.
actor Gate {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        guard !isOpen else { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func open() {
        isOpen = true
        waiters.forEach { $0.resume() }
        waiters.removeAll()
    }
}

struct TimedOut: Error, CustomStringConvertible {
    let events: [PipelineEvent]
    var description: String { "Timed out. Events so far: \(events)" }
}

/// Collects a pipeline's events in the background so tests can wait for a condition.
final class EventRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [PipelineEvent] = []
    private var ended = false
    private var task: Task<Void, Never>?

    init(_ stream: AsyncStream<PipelineEvent>) {
        task = Task { [weak self] in
            for await event in stream {
                self?.lock.withLock { self?.recorded.append(event) }
            }
            self?.lock.withLock { self?.ended = true }
        }
    }

    var events: [PipelineEvent] { lock.withLock { recorded } }
    var hasEnded: Bool { lock.withLock { ended } }

    /// Polls until `condition` holds for the events so far, or throws `TimedOut`.
    @discardableResult
    func wait(
        timeout: Duration = .seconds(2),
        until condition: ([PipelineEvent]) -> Bool
    ) async throws -> [PipelineEvent] {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            let snapshot = events
            if condition(snapshot) { return snapshot }
            try await Task.sleep(for: .milliseconds(5))
        }
        throw TimedOut(events: events)
    }
}

extension PipelineEvent {
    var transcript: TranscriptEntry? {
        if case .transcript(let entry) = self { entry } else { nil }
    }

    var speech: SpeechChunk? {
        if case .speech(let chunk) = self { chunk } else { nil }
    }

    var isModelError: Bool {
        if case .modelError = self { true } else { false }
    }

    var isFatal: Bool {
        if case .fatal = self { true } else { false }
    }

    var isUnintelligible: Bool {
        if case .unintelligible = self { true } else { false }
    }
}
```

- [ ] **Step 2: Write the failing flow tests**

`TranslationPipelineTests.swift`:

```swift
import Foundation
import Testing
@testable import TranslatorCore

let enToEs = Direction(source: .english, target: .spanish)
/// 100 ms of audible 16 kHz PCM; the content doesn't matter to the fakes.
let samplePhrase = [Int16](repeating: 1000, count: 1600)

func makePipeline(model: FakeModel, voice: FakeVoice = FakeVoice()) -> TranslationPipeline {
    TranslationPipeline(model: model, voice: voice, configuration: .init(direction: enToEs))
}

@Suite struct TranslationPipelineFlowTests {
    @Test func emptyModelOutputIsNoSpeechAndNotRemembered() async throws {
        let pipeline = makePipeline(model: FakeModel(answers: [""]))
        let recorder = EventRecorder(pipeline.events)
        await pipeline.submit(samplePhrase)
        let events = try await recorder.wait { $0.contains(.noSpeech(phraseID: 1)) }
        #expect(events == [.translating(phraseID: 1), .noSpeech(phraseID: 1)])
        #expect(await pipeline.rememberedPhrases.isEmpty)
    }

    @Test func modelReceivesAWAVAndTheServicePrompts() async throws {
        let model = FakeModel(answers: [""])
        let pipeline = makePipeline(model: model)
        let recorder = EventRecorder(pipeline.events)
        await pipeline.submit(samplePhrase)
        try await recorder.wait { $0.contains(.noSpeech(phraseID: 1)) }
        let call = try #require(model.calls.first)
        #expect(call.wav == WAVEncoder.encode(samplePhrase, sampleRate: 16_000))
        let prompts = PromptBuilder().build(context: [], direction: enToEs)
        #expect(call.system == prompts.system)
        #expect(call.user == prompts.user)
    }

    @Test func transcriptComesFirstThenSpeechInSentenceOrder() async throws {
        let voice = FakeVoice()
        let pipeline = makePipeline(model: FakeModel(answers: ["English: a b c\nSpanish: uno. dos. tres."]), voice: voice)
        let recorder = EventRecorder(pipeline.events)
        await pipeline.submit(samplePhrase)
        let events = try await recorder.wait { $0.contains(.speechDone(phraseID: 1)) }

        let transcript = try #require(events.compactMap(\.transcript).first)
        #expect(transcript.phraseID == 1)
        #expect(transcript.source == "a b c")
        #expect(transcript.target == "uno. dos. tres.")
        #expect(transcript.isValid)
        #expect(transcript.firstTokenSeconds != nil)

        let speech = events.compactMap(\.speech)
        #expect(speech.map(\.text) == ["uno.", "dos.", "tres."])
        #expect(speech.map(\.sentenceIndex) == [0, 1, 2])
        #expect(voice.spoken == ["uno.", "dos.", "tres."])

        let transcriptIndex = try #require(events.firstIndex { $0.transcript != nil })
        let firstSpeechIndex = try #require(events.firstIndex { $0.speech != nil })
        #expect(transcriptIndex < firstSpeechIndex)
    }

    @Test func aFailedSentenceIsSkippedAndTheRestKeepTheirOrder() async throws {
        struct Boom: Error {}
        let voice = FakeVoice { _, index in
            if index == 1 { throw Boom() }
            return SynthesizedAudio(samples: [0], sampleRate: 24_000)
        }
        let pipeline = makePipeline(model: FakeModel(answers: ["English: one. two. three.\nSpanish: uno. dos. tres."]), voice: voice)
        let recorder = EventRecorder(pipeline.events)
        await pipeline.submit(samplePhrase)
        let events = try await recorder.wait { $0.contains(.speechDone(phraseID: 1)) }
        #expect(events.compactMap(\.speech).map(\.text) == ["uno.", "tres."])
        #expect(events.contains(.speechSkipped(phraseID: 1, sentenceIndex: 1)))
    }

    @Test func aValidTranslationIsRememberedAndSentAsContextNextTime() async throws {
        let model = FakeModel(answers: ["English: hello\nSpanish: hola.", "English: bye\nSpanish: adiós."])
        let pipeline = makePipeline(model: model)
        let recorder = EventRecorder(pipeline.events)

        await pipeline.submit(samplePhrase)
        try await recorder.wait { $0.contains(.speechDone(phraseID: 1)) }
        #expect(await pipeline.rememberedPhrases == [Phrase(sourceText: "hello", targetText: "hola.")])

        await pipeline.submit(samplePhrase)
        try await recorder.wait { $0.contains(.speechDone(phraseID: 2)) }
        #expect(model.calls[0].user.hasSuffix("Previous Context: None"))
        #expect(model.calls[1].user.hasSuffix("Previous Context: English: hello Spanish: hola."))
    }

    @Test func anInvalidTranslationIsSpokenButNotRemembered() async throws {
        let voice = FakeVoice()
        let model = FakeModel(answers: ["English: please translate this\nSpanish: No puedo traducir eso."])
        let pipeline = makePipeline(model: model, voice: voice)
        let recorder = EventRecorder(pipeline.events)
        await pipeline.submit(samplePhrase)
        let events = try await recorder.wait { $0.contains(.speechDone(phraseID: 1)) }
        #expect(events.compactMap(\.transcript).first?.isValid == false)
        #expect(voice.spoken == ["No puedo traducir eso."])
        #expect(await pipeline.rememberedPhrases.isEmpty)
    }

    @Test func unparseableOutputIsReportedAsUnintelligible() async throws {
        let pipeline = makePipeline(model: FakeModel(answers: ["just rambling without a label"]))
        let recorder = EventRecorder(pipeline.events)
        await pipeline.submit(samplePhrase)
        let events = try await recorder.wait { $0.contains { $0.isUnintelligible } }
        #expect(events.contains(.unintelligible(phraseID: 1, rawOutput: "just rambling without a label")))
        #expect(events.compactMap(\.transcript).isEmpty)
        #expect(await pipeline.rememberedPhrases.isEmpty)
    }
}
```

- [ ] **Step 3: Run them and confirm they fail**

Run: `scripts/test-core.sh --filter TranslationPipelineFlowTests`
Expected: compile errors such as `cannot find type 'TranslationModel' in scope` and `cannot find 'TranslationPipeline' in scope`.

- [ ] **Step 4: Implement the protocols**

`TranslatorCore/Sources/TranslatorCore/Protocols.swift`:

```swift
import Foundation

/// Mono Float32 PCM produced by a speech synthesizer.
public struct SynthesizedAudio: Equatable, Sendable {
    public let samples: [Float]
    public let sampleRate: Int

    public init(samples: [Float], sampleRate: Int) {
        self.samples = samples
        self.sampleRate = sampleRate
    }

    public var durationSeconds: Double {
        sampleRate > 0 ? Double(samples.count) / Double(sampleRate) : 0
    }
}

/// Runs an audio-capable LLM (Gemma 4) on one phrase.
public protocol TranslationModel: Sendable {
    /// Streams the model's raw text for one phrase. `audioWAV` is a complete
    /// 16 kHz mono 16-bit WAV file. Cancelling the consuming task must stop generation.
    func translate(audioWAV: Data, systemPrompt: String, userPrompt: String) -> AsyncThrowingStream<String, Error>
}

/// Turns one sentence into speech.
public protocol SpeechSynthesizer: Sendable {
    func synthesize(_ text: String, language: Language) async throws -> SynthesizedAudio
}
```

- [ ] **Step 5: Implement the pipeline**

`TranslatorCore/Sources/TranslatorCore/TranslationPipeline.swift`:

```swift
import Foundation

/// What the pipeline reports, in order, to the UI and audio layers.
public enum PipelineEvent: Equatable, Sendable {
    /// Stage 1 started a phrase (UI status: "Translating").
    case translating(phraseID: Int)
    /// The model produced nothing (silence or noise). Nothing is shown or remembered.
    case noSpeech(phraseID: Int)
    /// The model answered, but not in the two-line format ("Couldn't make that out").
    case unintelligible(phraseID: Int, rawOutput: String)
    /// A transcript row is ready to show.
    case transcript(TranscriptEntry)
    /// One synthesized sentence, ready to play. Sentences arrive in order.
    case speech(SpeechChunk)
    /// Synthesis failed for one sentence, so it is skipped.
    case speechSkipped(phraseID: Int, sentenceIndex: Int)
    /// Every sentence of the phrase has been synthesized or skipped.
    case speechDone(phraseID: Int)
    /// The model threw for this phrase.
    case modelError(phraseID: Int, message: String)
    /// Too many model errors in a row. The pipeline has stopped.
    case fatal(message: String)
}

public struct TranscriptEntry: Equatable, Sendable {
    public let phraseID: Int
    public let source: String
    public let target: String
    /// False when the translation failed validation: it's shown and spoken, but not remembered.
    public let isValid: Bool
    /// From submit to the model's first text.
    public let firstTokenSeconds: Double?
    /// From submit to the model finishing.
    public let modelSeconds: Double
}

public struct SpeechChunk: Equatable, Sendable {
    public let phraseID: Int
    public let sentenceIndex: Int
    public let text: String
    public let audio: SynthesizedAudio
    public let synthesisSeconds: Double
}

/// The svc's per-phrase flow, run on the phone.
///
/// Stage 1 (model) takes one phrase at a time: prompts with context, model,
/// parse, validate, remember. Stage 2 (speech) synthesizes each translation
/// sentence by sentence, in order. Stage 1 can start the next phrase while
/// stage 2 is still working on the previous one.
public actor TranslationPipeline {
    public struct Configuration: Sendable {
        public var direction: Direction
        public var inputSampleRate = 16_000
        public var maxConsecutiveModelErrors = 3
        public var contextSize = 10
        public var prompts = PromptBuilder()
        public var validator = TranslationValidator()

        public init(direction: Direction) {
            self.direction = direction
        }
    }

    /// Single-consumer stream of everything the pipeline does. Ends on `stop()`.
    public nonisolated let events: AsyncStream<PipelineEvent>

    private let eventSink: AsyncStream<PipelineEvent>.Continuation
    private let model: any TranslationModel
    private let voice: any SpeechSynthesizer
    private let configuration: Configuration
    private var context: ConversationContext
    private var phraseSink: AsyncStream<PendingPhrase>.Continuation?
    private var speechSink: AsyncStream<PendingSpeech>.Continuation?
    private var stageTasks: [Task<Void, Never>] = []
    private var nextPhraseID = 1
    private var consecutiveModelErrors = 0
    private var isStopped = false

    public init(model: any TranslationModel, voice: any SpeechSynthesizer, configuration: Configuration) {
        self.model = model
        self.voice = voice
        self.configuration = configuration
        self.context = ConversationContext(maxPhrases: configuration.contextSize)
        (events, eventSink) = AsyncStream.makeStream(of: PipelineEvent.self)
    }

    /// Queues a finished phrase (16 kHz mono PCM). Returns its id, or nil once stopped.
    @discardableResult
    public func submit(_ samples: [Int16]) -> Int? {
        guard !isStopped else { return nil }
        startStagesIfNeeded()
        let id = nextPhraseID
        nextPhraseID += 1
        phraseSink?.yield(PendingPhrase(id: id, samples: samples, submittedAt: .now))
        return id
    }

    /// Cancels in-flight work and ends `events`. Safe to call more than once.
    public func stop() {
        guard !isStopped else { return }
        isStopped = true
        phraseSink?.finish()
        speechSink?.finish()
        stageTasks.forEach { $0.cancel() }
        eventSink.finish()
    }

    /// What's remembered for this session's direction (for tests and Diagnostics).
    public var rememberedPhrases: [Phrase] {
        context.phrases(for: configuration.direction)
    }

    private func startStagesIfNeeded() {
        guard stageTasks.isEmpty else { return }
        let (phrases, phraseSink) = AsyncStream.makeStream(of: PendingPhrase.self)
        let (speech, speechSink) = AsyncStream.makeStream(of: PendingSpeech.self)
        self.phraseSink = phraseSink
        self.speechSink = speechSink
        stageTasks = [
            Task { [weak self] in
                for await phrase in phrases { await self?.translate(phrase) }
            },
            Task { [weak self] in
                for await item in speech { await self?.speak(item) }
            },
        ]
    }

    private func translate(_ phrase: PendingPhrase) async {
        guard !isStopped else { return }
        emit(.translating(phraseID: phrase.id))

        let direction = configuration.direction
        let prompts = configuration.prompts.build(context: context.phrases(for: direction), direction: direction)
        let wav = WAVEncoder.encode(phrase.samples, sampleRate: configuration.inputSampleRate)

        var raw = ""
        var firstTokenSeconds: Double?
        do {
            for try await delta in model.translate(audioWAV: wav, systemPrompt: prompts.system, userPrompt: prompts.user) {
                if firstTokenSeconds == nil {
                    firstTokenSeconds = phrase.submittedAt.duration(to: .now).seconds
                }
                raw += delta
            }
        } catch {
            guard !isStopped, !Task.isCancelled, !(error is CancellationError) else { return }
            recordModelError(error, phraseID: phrase.id)
            return
        }
        guard !isStopped, !Task.isCancelled else { return }
        consecutiveModelErrors = 0
        let modelSeconds = phrase.submittedAt.duration(to: .now).seconds

        // No content (noise, silence) is a valid no-speech outcome, not an error.
        guard !raw.trimmed.isEmpty else {
            emit(.noSpeech(phraseID: phrase.id))
            return
        }
        guard let parsed = try? TranslationParser.parse(raw) else {
            emit(.unintelligible(phraseID: phrase.id, rawOutput: raw))
            return
        }

        let isValid = configuration.validator.isValid(source: parsed.source, target: parsed.target)
        emit(.transcript(TranscriptEntry(
            phraseID: phrase.id,
            source: parsed.source,
            target: parsed.target,
            isValid: isValid,
            firstTokenSeconds: firstTokenSeconds,
            modelSeconds: modelSeconds
        )))
        // Remember before speaking, so the next phrase already has this one as context.
        if isValid {
            context.append(Phrase(sourceText: parsed.source, targetText: parsed.target), for: direction)
        }
        speechSink?.yield(PendingSpeech(phraseID: phrase.id, text: parsed.target))
    }

    private func recordModelError(_ error: any Error, phraseID: Int) {
        consecutiveModelErrors += 1
        emit(.modelError(phraseID: phraseID, message: String(describing: error)))
        if consecutiveModelErrors >= configuration.maxConsecutiveModelErrors {
            emit(.fatal(message: "Translation failed \(consecutiveModelErrors) times in a row."))
            stop()
        }
    }

    private func speak(_ item: PendingSpeech) async {
        for (index, sentence) in SentenceSplitter.split(item.text).enumerated() {
            guard !isStopped, !Task.isCancelled else { return }
            let start = ContinuousClock.now
            do {
                let audio = try await voice.synthesize(sentence, language: configuration.direction.target)
                guard !isStopped, !Task.isCancelled else { return }
                emit(.speech(SpeechChunk(
                    phraseID: item.phraseID,
                    sentenceIndex: index,
                    text: sentence,
                    audio: audio,
                    synthesisSeconds: start.duration(to: .now).seconds
                )))
            } catch {
                guard !isStopped, !Task.isCancelled else { return }
                emit(.speechSkipped(phraseID: item.phraseID, sentenceIndex: index))
            }
        }
        guard !isStopped else { return }
        emit(.speechDone(phraseID: item.phraseID))
    }

    private func emit(_ event: PipelineEvent) {
        eventSink.yield(event)
    }
}

private struct PendingPhrase: Sendable {
    let id: Int
    let samples: [Int16]
    let submittedAt: ContinuousClock.Instant
}

private struct PendingSpeech: Sendable {
    let phraseID: Int
    let text: String
}

extension Duration {
    var seconds: Double {
        Double(components.seconds) + Double(components.attoseconds) * 1e-18
    }
}
```

- [ ] **Step 6: Run the tests and confirm they pass**

Run: `scripts/test-core.sh --filter TranslationPipelineFlowTests`
Expected: 7 tests pass. Fix any Swift 6 concurrency diagnostics in the implementation without weakening the tests. For example, if `[weak self]` captures are rejected, capture `self` strongly; `stop()` ends both loops, so the tasks still finish.

- [ ] **Step 7: Run the whole suite**

Run: `scripts/test-core.sh`
Expected: all tests pass.

- [ ] **Step 8: Commit**

```bash
git add TranslatorCore
git commit -m "Add two-stage translation pipeline with engine protocols"
```

---

### Task 10: Pipeline concurrency, error limit and stop

These tests check behavior that Task 9's implementation should already provide. If one fails, fix `TranslationPipeline.swift`, not the test.

**Files:**
- Test: `TranslatorCore/Tests/TranslatorCoreTests/TranslationPipelineConcurrencyTests.swift`
- Modify (only if a test fails): `TranslatorCore/Sources/TranslatorCore/TranslationPipeline.swift`

- [ ] **Step 1: Write the tests**

```swift
import Foundation
import Testing
@testable import TranslatorCore

@Suite struct TranslationPipelineConcurrencyTests {
    @Test func theNextPhraseIsTranslatedWhileSpeechIsBusy() async throws {
        let gate = Gate()
        let voice = FakeVoice { _, _ in
            await gate.wait()
            return SynthesizedAudio(samples: [0], sampleRate: 24_000)
        }
        let model = FakeModel(answers: ["English: one\nSpanish: uno.", "English: two\nSpanish: dos."])
        let pipeline = makePipeline(model: model, voice: voice)
        let recorder = EventRecorder(pipeline.events)

        await pipeline.submit(samplePhrase)
        await pipeline.submit(samplePhrase)
        // Phrase 2's transcript arrives while phrase 1's speech is still held at the gate.
        let events = try await recorder.wait { $0.contains { $0.transcript?.phraseID == 2 } }
        #expect(!events.contains(.speechDone(phraseID: 1)))

        await gate.open()
        let done = try await recorder.wait { $0.contains(.speechDone(phraseID: 2)) }
        #expect(done.compactMap(\.speech).map(\.text) == ["uno.", "dos."])
    }

    @Test func phrasesAreTranslatedOneAtATimeInOrder() async throws {
        let gate = Gate()
        let model = FakeModel { index in
            if index == 0 { await gate.wait() }
            return index == 0 ? "English: one\nSpanish: uno." : "English: two\nSpanish: dos."
        }
        let pipeline = makePipeline(model: model)
        let recorder = EventRecorder(pipeline.events)

        await pipeline.submit(samplePhrase)
        await pipeline.submit(samplePhrase)
        try await recorder.wait { $0.contains(.translating(phraseID: 1)) }
        try await Task.sleep(for: .milliseconds(50))
        #expect(model.calls.count == 1)

        await gate.open()
        let events = try await recorder.wait { $0.contains(.speechDone(phraseID: 2)) }
        #expect(events.compactMap(\.transcript).map(\.phraseID) == [1, 2])
    }

    @Test func threeModelErrorsInARowStopThePipeline() async throws {
        struct Down: Error {}
        let pipeline = makePipeline(model: FakeModel { _ in throw Down() })
        let recorder = EventRecorder(pipeline.events)
        for _ in 0..<3 { await pipeline.submit(samplePhrase) }

        let events = try await recorder.wait { $0.contains { $0.isFatal } }
        #expect(events.filter(\.isModelError).count == 3)
        #expect(await pipeline.submit(samplePhrase) == nil)
        try await recorder.wait { _ in recorder.hasEnded }
    }

    @Test func aSuccessResetsTheErrorCount() async throws {
        struct Down: Error {}
        // Calls 0, 1, 3 and 4 fail; call 2 succeeds (no speech). That's never 3 in a row.
        let model = FakeModel { index in
            if index == 2 { return "" }
            throw Down()
        }
        let pipeline = makePipeline(model: model)
        let recorder = EventRecorder(pipeline.events)
        for _ in 0..<5 { await pipeline.submit(samplePhrase) }

        let events = try await recorder.wait { events in
            events.filter { $0.isModelError || $0 == .noSpeech(phraseID: 3) }.count == 5
        }
        #expect(!events.contains { $0.isFatal })
    }

    @Test func stopCancelsInFlightWorkAndEndsEvents() async throws {
        let gate = Gate()
        let model = FakeModel { _ in
            await gate.wait()
            return "English: hi\nSpanish: hola."
        }
        let pipeline = makePipeline(model: model)
        let recorder = EventRecorder(pipeline.events)

        await pipeline.submit(samplePhrase)
        try await recorder.wait { $0.contains(.translating(phraseID: 1)) }
        await pipeline.stop()
        await gate.open()
        try await recorder.wait { _ in recorder.hasEnded }
        try await Task.sleep(for: .milliseconds(50))

        #expect(recorder.events == [.translating(phraseID: 1)])
        #expect(await pipeline.submit(samplePhrase) == nil)
    }

    @Test func stopDuringSpeechDropsTheRemainingSentences() async throws {
        let gate = Gate()
        let voice = FakeVoice { _, _ in
            await gate.wait()
            return SynthesizedAudio(samples: [0], sampleRate: 24_000)
        }
        let pipeline = makePipeline(model: FakeModel(answers: ["English: a. b.\nSpanish: uno. dos."]), voice: voice)
        let recorder = EventRecorder(pipeline.events)

        await pipeline.submit(samplePhrase)
        // Wait until stage 2 is inside the first synthesis call, held at the gate.
        try await recorder.wait { _ in voice.spoken == ["uno."] }
        await pipeline.stop()
        await gate.open()
        try await recorder.wait { _ in recorder.hasEnded }
        try await Task.sleep(for: .milliseconds(50))

        #expect(recorder.events.compactMap(\.speech).isEmpty)
        #expect(voice.spoken == ["uno."])
    }
}
```

- [ ] **Step 2: Run the tests**

Run: `scripts/test-core.sh --filter TranslationPipelineConcurrencyTests`
Expected: 6 tests pass. If one fails, fix the pipeline and re-run the full suite (`scripts/test-core.sh`).

- [ ] **Step 3: Run each new test 20 times to catch flakiness**

Run: `for i in $(seq 1 20); do scripts/test-core.sh --filter TranslationPipelineConcurrencyTests 2>&1 | grep -E "passed|failed" | tail -1; done`
Expected: 20 lines reporting a pass and none reporting a failure. If anything is flaky, fix the race in the pipeline (or in a fake's synchronization), not by raising timeouts.

- [ ] **Step 4: Commit**

```bash
git add TranslatorCore
git commit -m "Test pipeline concurrency, error limit and stop"
```

---

### Task 11: ArchiveKit, streaming bzip2

**Files:**
- Modify: `TranslatorCore/Package.swift`
- Create: `TranslatorCore/Sources/CBZip2/module.modulemap`
- Create: `TranslatorCore/Sources/CBZip2/shim.h`
- Create: `TranslatorCore/Sources/ArchiveKit/BZip2Decompressor.swift`
- Test: `TranslatorCore/Tests/ArchiveKitTests/BZip2DecompressorTests.swift`

- [ ] **Step 1: Add the targets to the manifest**

Replace `TranslatorCore/Package.swift` with:

```swift
// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "TranslatorCore",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "TranslatorCore", targets: ["TranslatorCore"]),
        .library(name: "ArchiveKit", targets: ["ArchiveKit"]),
    ],
    targets: [
        .target(name: "TranslatorCore"),
        .systemLibrary(name: "CBZip2", path: "Sources/CBZip2"),
        .target(name: "ArchiveKit", dependencies: ["CBZip2"]),
        .testTarget(name: "TranslatorCoreTests", dependencies: ["TranslatorCore"]),
        .testTarget(name: "ArchiveKitTests", dependencies: ["ArchiveKit", "CBZip2"]),
    ]
)
```

`TranslatorCore/Sources/CBZip2/module.modulemap`:

```
module CBZip2 [system] {
    header "shim.h"
    link "bz2"
    export *
}
```

`TranslatorCore/Sources/CBZip2/shim.h`:

```c
#include <bzlib.h>
```

- [ ] **Step 2: Write the failing test**

```swift
import CBZip2
import Foundation
import Testing
@testable import ArchiveKit

/// Compresses with the system libbz2, for building test inputs.
func bzip2(_ input: Data) -> Data {
    var destinationLength = UInt32(input.count + input.count / 100 + 600)
    var destination = [CChar](repeating: 0, count: Int(destinationLength))
    var source = input.map { CChar(bitPattern: $0) }
    let status = BZ2_bzBuffToBuffCompress(&destination, &destinationLength, &source, UInt32(source.count), 9, 0, 0)
    precondition(status == BZ_OK, "bzip2 compression failed: \(status)")
    return Data(destination.prefix(Int(destinationLength)).map { UInt8(bitPattern: $0) })
}

/// Deterministic, poorly compressible test data.
func pseudoRandomData(count: Int, seed: UInt64 = 42) -> Data {
    var state = seed
    var bytes = [UInt8](repeating: 0, count: count)
    for index in bytes.indices {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        bytes[index] = UInt8(truncatingIfNeeded: state >> 33)
    }
    return Data(bytes)
}

private func decompressAll(_ compressed: Data, chunkSize: Int) throws -> (Data, Bool) {
    let decompressor = try BZip2Decompressor()
    var output = Data()
    var offset = 0
    while offset < compressed.count {
        let end = min(offset + chunkSize, compressed.count)
        try decompressor.decompress(compressed.subdata(in: offset..<end)) { output.append($0) }
        offset = end
    }
    return (output, decompressor.isAtStreamEnd)
}

@Suite struct BZip2DecompressorTests {
    @Test func roundTripsDataLargerThanTheOutputBuffer() throws {
        let original = pseudoRandomData(count: 3 * 1024 * 1024)
        let (output, ended) = try decompressAll(bzip2(original), chunkSize: 64 * 1024)
        #expect(output == original)
        #expect(ended)
    }

    @Test func handlesTinyInputChunks() throws {
        let original = Data("hello hello hello bzip2".utf8)
        let (output, ended) = try decompressAll(bzip2(original), chunkSize: 1)
        #expect(output == original)
        #expect(ended)
    }

    @Test func decodesConcatenatedStreams() throws {
        let first = pseudoRandomData(count: 10_000, seed: 1)
        let second = pseudoRandomData(count: 20_000, seed: 2)
        let (output, ended) = try decompressAll(bzip2(first) + bzip2(second), chunkSize: 4096)
        #expect(output == first + second)
        #expect(ended)
    }

    @Test func reportsATruncatedStream() throws {
        let compressed = bzip2(pseudoRandomData(count: 100_000))
        let (_, ended) = try decompressAll(compressed.prefix(compressed.count / 2), chunkSize: 4096)
        #expect(!ended)
    }

    @Test func rejectsCorruptData() throws {
        let decompressor = try BZip2Decompressor()
        #expect(throws: BZip2Error.self) {
            try decompressor.decompress(Data("definitely not bzip2 data".utf8)) { _ in }
        }
    }
}
```

- [ ] **Step 3: Run it and confirm it fails**

Run: `scripts/test-core.sh --filter BZip2DecompressorTests`
Expected: compile error `cannot find 'BZip2Decompressor' in scope`, or SwiftPM reporting that the `ArchiveKit` target has no sources.

- [ ] **Step 4: Implement**

`TranslatorCore/Sources/ArchiveKit/BZip2Decompressor.swift`:

```swift
import CBZip2
import Foundation

public enum BZip2Error: Error, Equatable {
    case initFailed(Int32)
    case corruptData(Int32)
    case truncated
}

/// Streaming bzip2 decompression on the system libbz2. Feed compressed bytes in
/// chunks of any size and decompressed bytes come out of `sink` in order. Files
/// made of several concatenated bzip2 streams (as parallel compressors write
/// them) are decoded as one.
public final class BZip2Decompressor {
    // libbz2 keeps a pointer back to this struct, so it must never move.
    private let stream: UnsafeMutablePointer<bz_stream>
    private var output = [CChar](repeating: 0, count: 1 << 20)
    private var isInitialized = false

    /// True when the input so far ends exactly at the end of a bzip2 stream.
    public private(set) var isAtStreamEnd = false

    public init() throws {
        stream = .allocate(capacity: 1)
        stream.initialize(to: bz_stream())
        try start()
    }

    deinit {
        if isInitialized { BZ2_bzDecompressEnd(stream) }
        stream.deinitialize(count: 1)
        stream.deallocate()
    }

    public func decompress(_ input: Data, sink: (Data) throws -> Void) throws {
        guard !input.isEmpty else { return }
        try input.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            stream.pointee.next_in = UnsafeMutablePointer(mutating: raw.bindMemory(to: CChar.self).baseAddress)
            stream.pointee.avail_in = UInt32(raw.count)
            var outputFull = false
            while stream.pointee.avail_in > 0 || outputFull {
                if isAtStreamEnd {
                    guard stream.pointee.avail_in > 0 else { break }
                    try restartForNextStream()
                }
                outputFull = try decompressStep(sink: sink)
            }
        }
    }

    private func start() throws {
        let status = BZ2_bzDecompressInit(stream, 0, 0)
        guard status == BZ_OK else { throw BZip2Error.initFailed(status) }
        isInitialized = true
        isAtStreamEnd = false
    }

    private func restartForNextStream() throws {
        let nextIn = stream.pointee.next_in
        let availIn = stream.pointee.avail_in
        BZ2_bzDecompressEnd(stream)
        isInitialized = false
        try start()
        stream.pointee.next_in = nextIn
        stream.pointee.avail_in = availIn
    }

    /// One BZ2_bzDecompress call. Returns true if the output buffer filled up,
    /// which means more output may be pending.
    private func decompressStep(sink: (Data) throws -> Void) throws -> Bool {
        let capacity = output.count
        let (status, produced) = output.withUnsafeMutableBufferPointer { buffer -> (Int32, Int) in
            stream.pointee.next_out = buffer.baseAddress
            stream.pointee.avail_out = UInt32(capacity)
            let status = BZ2_bzDecompress(stream)
            return (status, capacity - Int(stream.pointee.avail_out))
        }
        if produced > 0 {
            try sink(output.withUnsafeBufferPointer { Data(buffer: UnsafeBufferPointer(rebasing: $0[0..<produced])) })
        }
        switch status {
        case BZ_OK:
            return produced == capacity
        case BZ_STREAM_END:
            isAtStreamEnd = true
            return false
        default:
            throw BZip2Error.corruptData(status)
        }
    }
}
```

- [ ] **Step 5: Run the tests and confirm they pass**

Run: `scripts/test-core.sh --filter BZip2DecompressorTests`
Expected: 5 tests pass.

- [ ] **Step 6: Commit**

```bash
git add TranslatorCore
git commit -m "Add streaming bzip2 decompressor on system libbz2"
```

---

### Task 12: ArchiveKit, streaming tar extraction

**Files:**
- Create: `TranslatorCore/Sources/ArchiveKit/TarExtractor.swift`
- Test: `TranslatorCore/Tests/ArchiveKitTests/TarBuilder.swift`
- Test: `TranslatorCore/Tests/ArchiveKitTests/TarExtractorTests.swift`

- [ ] **Step 1: Write the test helper that builds tar archives**

`TarBuilder.swift`:

```swift
import Foundation

/// Builds tar archives byte by byte for tests: ustar headers, GNU long names and pax paths.
struct TarBuilder {
    private(set) var data = Data()

    mutating func addFile(_ name: String, contents: Data, type: UInt8 = UInt8(ascii: "0"), prefix: String = "") {
        data.append(Self.header(name: name, size: contents.count, type: type, prefix: prefix))
        data.append(contents)
        data.append(Data(count: (512 - contents.count % 512) % 512))
    }

    mutating func addDirectory(_ name: String) {
        data.append(Self.header(name: name, size: 0, type: UInt8(ascii: "5")))
    }

    mutating func addSymlink(_ name: String) {
        data.append(Self.header(name: name, size: 0, type: UInt8(ascii: "2")))
    }

    /// GNU tar's long-name convention: an "L" entry carrying the real name, then the file.
    mutating func addFileWithGNULongName(_ longName: String, contents: Data) {
        var name = Data(longName.utf8)
        name.append(0)
        addFile("././@LongLink", contents: name, type: UInt8(ascii: "L"))
        addFile(String(longName.prefix(99)), contents: contents)
    }

    /// pax convention: an "x" entry with a path record, then the file under a placeholder name.
    mutating func addFileWithPaxPath(_ path: String, contents: Data) {
        addFile("PaxHeader/placeholder", contents: Data(Self.paxRecord("path", path).utf8), type: UInt8(ascii: "x"))
        addFile("placeholder", contents: contents)
    }

    /// Two zero blocks mark the end of the archive.
    mutating func finish() {
        data.append(Data(count: 1024))
    }

    static func paxRecord(_ key: String, _ value: String) -> String {
        let body = " \(key)=\(value)\n"
        var length = body.utf8.count + 1
        while String(length).utf8.count + body.utf8.count != length {
            length = String(length).utf8.count + body.utf8.count
        }
        return "\(length)\(body)"
    }

    static func header(name: String, size: Int, type: UInt8, prefix: String = "") -> Data {
        var block = [UInt8](repeating: 0, count: 512)
        func put(_ string: String, at offset: Int, width: Int) {
            for (index, byte) in string.utf8.prefix(width).enumerated() { block[offset + index] = byte }
        }
        put(name, at: 0, width: 100)
        put("0000644", at: 100, width: 8)
        put("0000000", at: 108, width: 8)
        put("0000000", at: 116, width: 8)
        put(String(format: "%011o", size), at: 124, width: 12)
        put("00000000000", at: 136, width: 12)
        block[156] = type
        put("ustar", at: 257, width: 6)
        put("00", at: 263, width: 2)
        put(prefix, at: 345, width: 155)
        for index in 148..<156 { block[index] = 0x20 }
        let checksum = block.reduce(0) { $0 + Int($1) }
        put(String(format: "%06o", checksum), at: 148, width: 6)
        block[154] = 0
        block[155] = 0x20
        return Data(block)
    }
}
```

- [ ] **Step 2: Write the failing tests**

`TarExtractorTests.swift`:

```swift
import Foundation
import Testing
@testable import ArchiveKit

func makeTemporaryDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("ArchiveKitTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private func extract(_ archive: Data, chunkSize: Int = 4096, into destination: URL) throws -> TarExtractor {
    let extractor = TarExtractor(destination: destination)
    var offset = 0
    while offset < archive.count {
        let end = min(offset + chunkSize, archive.count)
        try extractor.consume(archive.subdata(in: offset..<end))
        offset = end
    }
    try extractor.finish()
    return extractor
}

private func contents(_ path: String, in directory: URL) throws -> String {
    try String(contentsOf: directory.appendingPathComponent(path), encoding: .utf8)
}

@Suite struct TarExtractorTests {
    @Test func extractsFilesAndDirectories() throws {
        var tar = TarBuilder()
        tar.addDirectory("kokoro/")
        tar.addFile("kokoro/model.onnx", contents: Data("onnx".utf8))
        tar.addFile("kokoro/espeak-ng-data/phontab", contents: Data(String(repeating: "p", count: 1500).utf8))
        tar.addFile("kokoro/empty.txt", contents: Data())
        tar.finish()

        let destination = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: destination) }
        let extractor = try extract(tar.data, into: destination)

        #expect(extractor.extractedFiles == ["kokoro/model.onnx", "kokoro/espeak-ng-data/phontab", "kokoro/empty.txt"])
        #expect(try contents("kokoro/model.onnx", in: destination) == "onnx")
        #expect(try contents("kokoro/espeak-ng-data/phontab", in: destination) == String(repeating: "p", count: 1500))
        #expect(try contents("kokoro/empty.txt", in: destination) == "")
    }

    @Test func joinsTheUstarPrefix() throws {
        var tar = TarBuilder()
        tar.addFile("voices.bin", contents: Data("v".utf8), prefix: "kokoro-multi-lang-v1_0")
        tar.finish()
        let destination = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: destination) }
        let extractor = try extract(tar.data, into: destination)
        #expect(extractor.extractedFiles == ["kokoro-multi-lang-v1_0/voices.bin"])
    }

    @Test func supportsGNULongNames() throws {
        let longPath = "kokoro/espeak-ng-data/" + String(repeating: "d", count: 90) + "/voices/file.txt"
        var tar = TarBuilder()
        tar.addFileWithGNULongName(longPath, contents: Data("long".utf8))
        tar.finish()
        let destination = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: destination) }
        let extractor = try extract(tar.data, into: destination)
        #expect(extractor.extractedFiles == [longPath])
        #expect(try contents(longPath, in: destination) == "long")
    }

    @Test func supportsPaxPaths() throws {
        let longPath = "kokoro/" + String(repeating: "e", count: 120) + "/lexicon.txt"
        var tar = TarBuilder()
        tar.addFileWithPaxPath(longPath, contents: Data("pax".utf8))
        tar.finish()
        let destination = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: destination) }
        let extractor = try extract(tar.data, into: destination)
        #expect(extractor.extractedFiles == [longPath])
        #expect(try contents(longPath, in: destination) == "pax")
    }

    @Test func givesTheSameResultForAnyChunkSize() throws {
        var tar = TarBuilder()
        tar.addFile("a/one.txt", contents: Data(String(repeating: "1", count: 700).utf8))
        tar.addFileWithPaxPath("a/" + String(repeating: "x", count: 110) + ".txt", contents: Data("two".utf8))
        tar.finish()
        for chunkSize in [1, 7, 511, 512, 513, 100_000] {
            let destination = try makeTemporaryDirectory()
            defer { try? FileManager.default.removeItem(at: destination) }
            let extractor = try extract(tar.data, chunkSize: chunkSize, into: destination)
            #expect(extractor.extractedFiles.count == 2, "chunk size \(chunkSize)")
            #expect(try contents("a/one.txt", in: destination) == String(repeating: "1", count: 700))
        }
    }

    @Test func skipsLinksAndAppleDoubleFiles() throws {
        var tar = TarBuilder()
        tar.addSymlink("kokoro/link")
        tar.addFile("kokoro/._model.onnx", contents: Data("resource fork".utf8))
        tar.addFile("kokoro/model.onnx", contents: Data("onnx".utf8))
        tar.finish()
        let destination = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: destination) }
        let extractor = try extract(tar.data, into: destination)
        #expect(extractor.extractedFiles == ["kokoro/model.onnx"])
        #expect(!FileManager.default.fileExists(atPath: destination.appendingPathComponent("kokoro/._model.onnx").path))
    }

    @Test func rejectsPathsThatEscapeTheDestination() throws {
        for evil in ["../evil.txt", "kokoro/../../evil.txt", "/etc/evil.txt"] {
            var tar = TarBuilder()
            tar.addFile(evil, contents: Data("x".utf8))
            tar.finish()
            let destination = try makeTemporaryDirectory()
            defer { try? FileManager.default.removeItem(at: destination) }
            #expect(throws: TarError.unsafePath(evil)) { try extract(tar.data, into: destination) }
        }
    }

    @Test func rejectsACorruptHeader() throws {
        var tar = TarBuilder()
        tar.addFile("kokoro/model.onnx", contents: Data("onnx".utf8))
        tar.finish()
        var corrupted = tar.data
        corrupted[0] = UInt8(ascii: "X")   // the name changes, so the checksum no longer matches
        let destination = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: destination) }
        #expect(throws: TarError.badChecksum(offset: 0)) { try extract(corrupted, into: destination) }
    }

    @Test func reportsATruncatedArchive() throws {
        var tar = TarBuilder()
        tar.addFile("kokoro/model.onnx", contents: Data(String(repeating: "m", count: 2000).utf8))
        let destination = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: destination) }
        #expect(throws: TarError.truncated) { try extract(tar.data.prefix(1000), into: destination) }
    }

    @Test(.enabled(if: FileManager.default.isExecutableFile(atPath: "/usr/bin/tar")))
    func readsArchivesFromTheSystemTar() throws {
        let source = try makeTemporaryDirectory()
        let destination = try makeTemporaryDirectory()
        let archiveDirectory = try makeTemporaryDirectory()
        defer {
            for url in [source, destination, archiveDirectory] { try? FileManager.default.removeItem(at: url) }
        }
        let longName = "espeak-ng-data/" + String(repeating: "n", count: 120) + "/dict"
        let files = ["model.onnx": "onnx", "voices.bin": "voices", longName: "long"]
        for (path, text) in files {
            let url = source.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        let archive = archiveDirectory.appendingPathComponent("test.tar")
        let tar = Process()
        tar.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        tar.arguments = ["--format", "pax", "-cf", archive.path, "-C", source.path, "."]
        tar.environment = ["COPYFILE_DISABLE": "1"]
        try tar.run()
        tar.waitUntilExit()
        #expect(tar.terminationStatus == 0)

        let extractor = try extract(try Data(contentsOf: archive), into: destination)
        #expect(Set(extractor.extractedFiles) == Set(files.keys))
        for (path, text) in files {
            #expect(try contents(path, in: destination) == text)
        }
    }
}
```

- [ ] **Step 3: Run them and confirm they fail**

Run: `scripts/test-core.sh --filter TarExtractorTests`
Expected: compile error `cannot find 'TarExtractor' in scope`.

- [ ] **Step 4: Implement**

`TranslatorCore/Sources/ArchiveKit/TarExtractor.swift`:

```swift
import Foundation

public enum TarError: Error, Equatable {
    case badChecksum(offset: Int64)
    case badSize(offset: Int64)
    case unsafePath(String)
    case truncated
}

/// Streaming tar extractor. Feed it bytes in chunks of any size and it writes
/// the archive's files under `destination`.
///
/// It handles ustar names (with the prefix field), GNU long names and pax
/// `path` records. Directories are created; links, devices and macOS
/// AppleDouble ("._*") files are skipped. Entries that would land outside
/// `destination` are rejected, because downloaded archives are untrusted.
public final class TarExtractor {
    public let destination: URL
    /// Relative paths of the files written so far, in archive order.
    public private(set) var extractedFiles: [String] = []

    private var buffer = Data()
    private var state = State.header
    private var offset: Int64 = 0
    private var pendingLongName: String?
    private var pendingPaxPath: String?

    private enum State {
        case header
        case content(Entry, remaining: Int64, padding: Int)
        case padding(Int)
        case finished
    }

    private enum Entry {
        case file(FileHandle, path: String)
        case longName(Data)
        case paxHeader(Data)
        case skip
    }

    public init(destination: URL) {
        self.destination = destination
    }

    public func consume(_ data: Data) throws {
        buffer.append(data)
        var cursor = buffer.startIndex
        defer {
            offset += Int64(cursor - buffer.startIndex)
            buffer.removeSubrange(buffer.startIndex..<cursor)
        }
        while true {
            let available = buffer.endIndex - cursor
            switch state {
            case .finished:
                cursor = buffer.endIndex   // whatever follows the end marker is padding
                return
            case .header:
                guard available >= 512 else { return }
                let block = [UInt8](buffer[cursor..<(cursor + 512)])
                try readHeader(block, at: offset + Int64(cursor - buffer.startIndex))
                cursor += 512
            case .content(let entry, let remaining, let padding):
                guard available > 0 else { return }
                let count = Int(min(Int64(available), remaining))
                let updated = try append(buffer[cursor..<(cursor + count)], to: entry)
                cursor += count
                if Int64(count) == remaining {
                    try complete(updated)
                    state = padding > 0 ? .padding(padding) : .header
                } else {
                    state = .content(updated, remaining: remaining - Int64(count), padding: padding)
                }
            case .padding(let remaining):
                guard available > 0 else { return }
                let count = min(available, remaining)
                cursor += count
                state = count == remaining ? .header : .padding(remaining - count)
            }
        }
    }

    /// Call after the last chunk. Throws if the archive stopped in the middle of an entry.
    public func finish() throws {
        switch state {
        case .finished:
            return
        case .header where buffer.isEmpty:
            return   // no end-of-archive marker, but every entry is complete
        default:
            throw TarError.truncated
        }
    }

    private func readHeader(_ block: [UInt8], at position: Int64) throws {
        // The archive ends with zero-filled blocks.
        if block.allSatisfy({ $0 == 0 }) {
            state = .finished
            return
        }
        guard checksumMatches(block) else { throw TarError.badChecksum(offset: position) }
        guard let size = parseSize(block[124..<136]) else { throw TarError.badSize(offset: position) }

        switch block[156] {
        case UInt8(ascii: "L"):
            try begin(.longName(Data()), size: size)
        case UInt8(ascii: "x"):
            try begin(.paxHeader(Data()), size: size)
        default:
            let rawPath = pendingPaxPath ?? pendingLongName ?? ustarPath(block)
            pendingPaxPath = nil
            pendingLongName = nil
            try begin(try entry(type: block[156], rawPath: rawPath), size: size)
        }
    }

    private func entry(type: UInt8, rawPath: String) throws -> Entry {
        guard let path = try safeRelativePath(rawPath) else { return .skip }
        let url = destination.appendingPathComponent(path)
        switch type {
        case 0, UInt8(ascii: "0"), UInt8(ascii: "7"):
            if path.split(separator: "/").last?.hasPrefix("._") == true { return .skip }
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
                throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: url.path])
            }
            return .file(try FileHandle(forWritingTo: url), path: path)
        case UInt8(ascii: "5"):
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            return .skip
        default:
            return .skip   // links, devices, global pax headers
        }
    }

    private func begin(_ entry: Entry, size: Int64) throws {
        guard size > 0 else {
            try complete(entry)
            state = .header
            return
        }
        state = .content(entry, remaining: size, padding: Int((512 - size % 512) % 512))
    }

    private func append(_ bytes: Data, to entry: Entry) throws -> Entry {
        switch entry {
        case .file(let handle, _):
            try handle.write(contentsOf: bytes)
            return entry
        case .longName(var data):
            data.append(bytes)
            return .longName(data)
        case .paxHeader(var data):
            data.append(bytes)
            return .paxHeader(data)
        case .skip:
            return entry
        }
    }

    private func complete(_ entry: Entry) throws {
        switch entry {
        case .file(let handle, let path):
            try handle.close()
            extractedFiles.append(path)
        case .longName(let data):
            pendingLongName = cString(Array(data))
        case .paxHeader(let data):
            if let path = paxPath(Array(data)) { pendingPaxPath = path }
        case .skip:
            break
        }
    }

    private func ustarPath(_ block: [UInt8]) -> String {
        let name = cString(block[0..<100])
        let isUstar = Array(block[257..<262]) == Array("ustar".utf8)
        let prefix = isUstar ? cString(block[345..<500]) : ""
        return prefix.isEmpty ? name : prefix + "/" + name
    }

    private func cString(_ bytes: some Collection<UInt8>) -> String {
        String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
    }

    /// Octal ASCII, or GNU base-256 for sizes too big for 11 octal digits.
    private func parseSize(_ field: ArraySlice<UInt8>) -> Int64? {
        if let first = field.first, first & 0x80 != 0 {
            var value = Int64(first & 0x7F)
            for byte in field.dropFirst() {
                guard value <= (Int64.max >> 8) else { return nil }
                value = (value << 8) | Int64(byte)
            }
            return value
        }
        let digits = cString(field).trimmingCharacters(in: .whitespaces)
        return digits.isEmpty ? 0 : Int64(digits, radix: 8)
    }

    private func checksumMatches(_ block: [UInt8]) -> Bool {
        guard let stored = Int(cString(block[148..<156]).trimmingCharacters(in: .whitespaces), radix: 8) else {
            return false
        }
        var unsigned = 0
        var signed = 0
        for (index, byte) in block.enumerated() {
            let value: UInt8 = (148..<156).contains(index) ? 0x20 : byte
            unsigned += Int(value)
            signed += Int(Int8(bitPattern: value))
        }
        return stored == unsigned || stored == signed
    }

    /// Reads the `path` record from a pax extended header ("<len> key=value\n" records).
    private func paxPath(_ bytes: [UInt8]) -> String? {
        var path: String?
        var index = 0
        while index < bytes.count {
            guard let space = bytes[index...].firstIndex(of: UInt8(ascii: " ")),
                  let length = Int(String(decoding: bytes[index..<space], as: UTF8.self)),
                  length > space - index + 1,
                  index + length <= bytes.count
            else { break }
            let record = bytes[(space + 1)..<(index + length - 1)]   // without the trailing newline
            if let equals = record.firstIndex(of: UInt8(ascii: "=")),
               String(decoding: record[..<equals], as: UTF8.self) == "path" {
                path = String(decoding: record[(equals + 1)...], as: UTF8.self)
            }
            index += length
        }
        return path
    }

    /// Normalizes an archive path, rejecting absolute paths and "..". Returns nil for "." entries.
    private func safeRelativePath(_ raw: String) throws -> String? {
        guard !raw.hasPrefix("/") else { throw TarError.unsafePath(raw) }
        var components: [Substring] = []
        for component in raw.split(separator: "/") where component != "." {
            guard component != ".." else { throw TarError.unsafePath(raw) }
            components.append(component)
        }
        return components.isEmpty ? nil : components.joined(separator: "/")
    }
}
```

- [ ] **Step 5: Run the tests and confirm they pass**

Run: `scripts/test-core.sh --filter TarExtractorTests`
Expected: 10 tests pass.

- [ ] **Step 6: Commit**

```bash
git add TranslatorCore
git commit -m "Add streaming tar extractor with path safety"
```

---

### Task 13: ArchiveKit, .tar.bz2 file extraction

**Files:**
- Create: `TranslatorCore/Sources/ArchiveKit/ArchiveExtractor.swift`
- Test: `TranslatorCore/Tests/ArchiveKitTests/ArchiveExtractorTests.swift`

- [ ] **Step 1: Write the failing tests**

```swift
import Foundation
import Testing
@testable import ArchiveKit

@Suite struct ArchiveExtractorTests {
    @Test func extractsATarBz2FileAndReportsProgress() throws {
        var tar = TarBuilder()
        tar.addDirectory("kokoro/")
        tar.addFile("kokoro/model.onnx", contents: pseudoRandomData(count: 2_500_000))
        tar.addFile("kokoro/tokens.txt", contents: Data("a 1\nb 2\n".utf8))
        tar.finish()

        let work = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: work) }
        let archive = work.appendingPathComponent("kokoro.tar.bz2")
        try bzip2(tar.data).write(to: archive)
        let destination = work.appendingPathComponent("out", isDirectory: true)

        var fractions: [Double] = []
        let files = try ArchiveExtractor.extractTarBz2(at: archive, to: destination) { fractions.append($0) }

        #expect(files == ["kokoro/model.onnx", "kokoro/tokens.txt"])
        #expect(try Data(contentsOf: destination.appendingPathComponent("kokoro/model.onnx")) == pseudoRandomData(count: 2_500_000))
        #expect(fractions.last == 1.0)
        #expect(fractions == fractions.sorted())
    }

    @Test func rejectsATruncatedArchive() throws {
        var tar = TarBuilder()
        tar.addFile("kokoro/model.onnx", contents: pseudoRandomData(count: 200_000))
        tar.finish()
        let work = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: work) }
        let compressed = bzip2(tar.data)
        let archive = work.appendingPathComponent("cut.tar.bz2")
        try compressed.prefix(compressed.count / 2).write(to: archive)

        #expect(throws: BZip2Error.truncated) {
            try ArchiveExtractor.extractTarBz2(at: archive, to: work.appendingPathComponent("out"))
        }
    }

    /// Opt-in check against the real model bundle:
    /// KOKORO_ARCHIVE=/path/to/kokoro-multi-lang-v1_0.tar.bz2 scripts/test-core.sh --filter extractsTheRealKokoroArchive
    @Test(.enabled(if: ProcessInfo.processInfo.environment["KOKORO_ARCHIVE"] != nil))
    func extractsTheRealKokoroArchive() throws {
        let archive = URL(fileURLWithPath: ProcessInfo.processInfo.environment["KOKORO_ARCHIVE"]!)
        let destination = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: destination) }
        let files = try ArchiveExtractor.extractTarBz2(at: archive, to: destination)
        #expect(files.contains { $0.hasSuffix("/model.onnx") })
        #expect(files.contains { $0.hasSuffix("/voices.bin") })
        #expect(files.contains { $0.hasSuffix("/tokens.txt") })
        #expect(files.contains { $0.contains("/espeak-ng-data/") })
    }
}
```

- [ ] **Step 2: Run them and confirm they fail**

Run: `scripts/test-core.sh --filter ArchiveExtractorTests`
Expected: compile error `cannot find 'ArchiveExtractor' in scope`.

- [ ] **Step 3: Implement**

`TranslatorCore/Sources/ArchiveKit/ArchiveExtractor.swift`:

```swift
import Foundation

public enum ArchiveExtractor {
    /// Extracts a .tar.bz2 file into `destination`, streaming it in 1 MB chunks so
    /// memory stays flat for large model bundles. `progress` receives the
    /// fraction of the compressed file processed so far. Returns the extracted
    /// files' relative paths.
    @discardableResult
    public static func extractTarBz2(
        at archive: URL,
        to destination: URL,
        progress: (Double) -> Void = { _ in }
    ) throws -> [String] {
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        let handle = try FileHandle(forReadingFrom: archive)
        defer { try? handle.close() }
        let attributes = try FileManager.default.attributesOfItem(atPath: archive.path)
        let total = (attributes[.size] as? NSNumber)?.int64Value ?? 0

        let decompressor = try BZip2Decompressor()
        let tar = TarExtractor(destination: destination)
        var read: Int64 = 0
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
            try decompressor.decompress(chunk) { try tar.consume($0) }
            read += Int64(chunk.count)
            if total > 0 { progress(Double(read) / Double(total)) }
        }
        guard decompressor.isAtStreamEnd else { throw BZip2Error.truncated }
        try tar.finish()
        return tar.extractedFiles
    }
}
```

- [ ] **Step 4: Run the tests and confirm they pass**

Run: `scripts/test-core.sh --filter ArchiveExtractorTests`
Expected: 2 tests pass and 1 is skipped (the real-archive test, unless `KOKORO_ARCHIVE` is set).

- [ ] **Step 5: Run the whole suite**

Run: `scripts/test-core.sh`
Expected: every test passes, apart from the opt-in real-archive test, which is skipped.

- [ ] **Step 6: Commit**

```bash
git add TranslatorCore
git commit -m "Add tar.bz2 extraction for model bundles"
```

---

## Done when

- `scripts/test-core.sh` passes, with only the opt-in real-archive test skipped.
- `TranslatorCore` has no UIKit or AVFoundation imports: `grep -rE "import (UIKit|AVFoundation|SwiftUI)" TranslatorCore/Sources` prints nothing.
- `git log --oneline` shows one commit per task, and `git remote -v` prints nothing.
