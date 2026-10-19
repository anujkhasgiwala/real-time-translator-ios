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
