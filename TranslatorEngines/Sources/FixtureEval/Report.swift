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
    /// The unparsed answer, or the model's error message. For a transcribed phrase, what
    /// went wrong with its speech, such as a timeout.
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

    /// Whether a voice ran for this phrase, even one that failed on every sentence.
    var hasSpeech: Bool {
        firstAudioSeconds != nil || synthesisSeconds != nil || audioSeconds != nil || skippedSentences != nil
    }

    /// What went wrong with a transcribed phrase's speech: sentences the voice skipped,
    /// and the detail, such as a speech timeout. Nil when nothing did.
    var speechTrouble: String? {
        guard hasTranscript else { return nil }
        var troubles: [String] = []
        if let skipped = skippedSentences, skipped > 0 {
            troubles.append(skipped == 1 ? "1 sentence skipped" : "\(skipped) sentences skipped")
        }
        if let detail {
            troubles.append(detail)
        }
        return troubles.isEmpty ? nil : troubles.joined(separator: ", ")
    }

    /// The progress line printed as each fixture finishes.
    public var line: String {
        let time = modelSeconds.map { String(format: "%5.2f s", $0) } ?? "       "
        var outcome = hasTranscript
            ? "\"\(heard ?? "")\" → \"\(translation ?? "")\""
            : detail.map(\.debugDescription) ?? ""
        if let speechTrouble {
            outcome += "  (\(speechTrouble))"
        }
        var line = "\(id)  \(left(status.rawValue, 14))  \(time)  \(outcome)"
        // A no-speech line has nothing after its padding.
        while line.hasSuffix(" ") {
            line.removeLast()
        }
        return line
    }
}

/// The run's settings and results, written by --out. Only written, never read back, so
/// older records missing a newer field don't need to decode.
public struct RunRecord: Encodable, Sendable {
    /// When the run started, in ISO 8601.
    public let date: String
    /// The hardware model, e.g. "Mac14,6" or "iPhone17,2".
    public let device: String
    /// The OS version, e.g. "Version 26.0 (Build 25A354)".
    public let os: String
    public let model: String
    public let backend: String
    public let activation: String
    public let prompt: String
    public let order: String
    public let seed: Int32?
    public let voice: String
    /// Loading the model.
    public let loadSeconds: Double
    /// Starting the voice, when one ran.
    public let voiceLoadSeconds: Double?
    public let results: [FixtureResult]

    public init(
        environment: RunEnvironment,
        model: String,
        backend: String,
        activation: String,
        prompt: String,
        order: String,
        seed: Int32?,
        voice: String,
        loadSeconds: Double,
        voiceLoadSeconds: Double?,
        results: [FixtureResult]
    ) {
        self.date = environment.date
        self.device = environment.device
        self.os = environment.os
        self.model = model
        self.backend = backend
        self.activation = activation
        self.prompt = prompt
        self.order = order
        self.seed = seed
        self.voice = voice
        self.loadSeconds = loadSeconds
        self.voiceLoadSeconds = voiceLoadSeconds
        self.results = results
    }
}

/// When and on what a run happened. Each `RunRecord` carries it, so records from the
/// Mac and the phone can be told apart and compared.
public struct RunEnvironment: Sendable, Equatable {
    /// ISO 8601 in local time, with the offset, e.g. "2026-10-19T14:30:00-07:00".
    public let date: String
    /// The hardware model, e.g. "Mac14,6" or "iPhone17,2".
    public let device: String
    /// The OS version, as ProcessInfo words it, e.g. "Version 26.0 (Build 25A354)".
    public let os: String

    public init(date: String, device: String, os: String) {
        self.date = date
        self.device = device
        self.os = os
    }

    /// This device, now.
    public static func current() -> RunEnvironment {
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = .current
        return RunEnvironment(
            date: formatter.string(from: Date()),
            device: hardwareModel(),
            os: ProcessInfo.processInfo.operatingSystemVersionString
        )
    }

    /// The model identifier, from sysctl. A Mac keeps it in hw.model, where hw.machine
    /// says "arm64"; an iPhone keeps it in hw.machine, where hw.model is a board name
    /// like "D94AP". The Simulator's hw.machine is the Mac's "arm64", so there it's the
    /// simulated device's identifier instead.
    static func hardwareModel() -> String {
        if isSimulator, let simulated = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] {
            return simulated
        }
        #if os(macOS)
        let name = "hw.model"
        #else
        let name = "hw.machine"
        #endif
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return "unknown" }
        var bytes = [UInt8](repeating: 0, count: size)
        guard sysctlbyname(name, &bytes, &size, nil, 0) == 0 else { return "unknown" }
        return String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
    }

    private static var isSimulator: Bool {
        #if targetEnvironment(simulator)
        true
        #else
        false
        #endif
    }
}

/// The end-of-run report: a per-language table, every number phrase, and anything that
/// needs a look: no valid translation, or speech that went wrong.
public func summary(of results: [FixtureResult]) -> [String] {
    var languages: [String] = []
    for result in results where !languages.contains(result.language) {
        languages.append(result.language)
    }
    let withSpeech = results.contains(where: \.hasSpeech)
    var header = "\(left("language", 9))  \(right("parsed", 6))  \(right("valid", 6))  \(right("similarity", 10))  "
        + "\(right("numbers", 7))  \(right("first token", 11))  \(right("model", 7))"
    if withSpeech {
        header += "  \(right("first audio", 11))  \(right("speech RTF", 10))"
    }
    var lines = [header]
    for language in languages {
        lines.append(row(language, results.filter { $0.language == language }, withSpeech: withSpeech))
    }
    lines.append(row("All", results, withSpeech: withSpeech))

    // A failed outcome (no speech, a model error) has no translation, so it counts as the
    // number not kept. That's on purpose, and tally_numbers.py counts the same way: a
    // number the listener never hears is lost.
    let numberPhrases = results.filter { $0.numbersRight != nil }
    if !numberPhrases.isEmpty {
        lines.append("")
        lines.append("Number phrases (✓ number kept, ✗ number lost or changed)")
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

    let problems = results.filter { $0.status != .ok || $0.speechTrouble != nil }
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
