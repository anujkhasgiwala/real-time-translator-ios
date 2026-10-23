import Foundation
import ModelStore
import TranslatorCore

public enum SupertonicError: Error, Equatable {
    /// A model file isn't where it should be.
    case missingFile(String)
    /// A model file isn't the pinned size, so it's incomplete or wrong.
    case wrongSize(String, expected: Int64, actual: Int64)
    /// The config, the character table or a voice couldn't be read.
    case badFile(String)
    /// ONNX Runtime failed, with its message.
    case runtime(String)
    /// The language has no tag the model knows.
    case noLanguage(Language)
    /// Synthesis produced no audio.
    case noAudio
}

/// Sentences the Setup screen can show as they are.
extension SupertonicError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case let .missingFile(name):
            "\(name) is missing, so the Supertonic voice can't start."
        case let .wrongSize(name, expected, actual):
            "\(name) came out at \(actual) bytes instead of \(expected), so the Supertonic voice can't start. Try the download again."
        case let .badFile(name):
            "\(name) couldn't be read, so the Supertonic voice can't start. Try the download again."
        case let .runtime(message):
            "The Supertonic voice failed: \(message)"
        case let .noLanguage(language):
            "The Supertonic voice can't speak \(language.rawValue)."
        case .noAudio:
            "The Supertonic voice produced no audio for this text."
        }
    }
}

/// Supertonic 3 (supertone-oss-archive/supertonic-3, 99M parameters) on ONNX Runtime, as the
/// pipeline's `SpeechSynthesizer`. The inference is a port of Supertonic's Swift example
/// (MIT) to the C API of the runtime sherpa-onnx links.
///
/// Why not Kokoro: sherpa-onnx's Kokoro skips every kanji and has no Malay voice. Heard back
/// by Gemma 4 E2B on the Mac, Supertonic came through as Kokoro did in English, Spanish and
/// Hindi (0.94–0.97 similarity), a little below it in French and Italian (0.94 and 0.98
/// against 0.99), and far above it in Japanese (0.99 against 0.83) and Malay (1.00 against
/// 0.88). It also took 0.26 s a second of audio on 2 threads, where Kokoro took 0.46.
///
/// - **`modelDirectory` must be a verified one.** `init` checks only that each file exists at
///   its pinned size; `ModelStore` checks the hashes.
/// - **Characters, not phonemes.** The text goes in as characters, through
///   `unicode_indexer.json`, tagged with its language ("<ja>…</ja>"), so kanji need no reading
///   and no espeak-ng. Malay has no tag of its own and is read as Indonesian, its close
///   relative: Gemma heard the Malay test sentences back word for word that way.
/// - **Numbers are written out in the target language** (`spokenText(_:language:)`), apart from
///   Japanese and French, whose digits it reads well: left to itself, it read "25" in English
///   in an Italian sentence, "24" for a Hindi "25", and garbled a Spanish and a Hindi "7:45".
/// - **Synthesis runs on its own serial queue,** one piece at a time, off the caller's executor.
/// - **Each call starts from fresh noise,** so the same text never sounds quite the same twice.
public final class SupertonicVoice: SpeechSynthesizer, @unchecked Sendable {
    /// The tag each language is read with.
    public static let languageTags: [Language: String] = [
        .english: "en", .spanish: "es", .hindi: "hi", .french: "fr", .italian: "it", .japanese: "ja", .malay: "id",
    ]
    /// The ten preset voices: female F1–F5 and male M1–M5.
    public static let voiceNames = ["F1", "F2", "F3", "F4", "F5", "M1", "M2", "M3", "M4", "M5"]
    public static let defaultVoice = "F1"
    public static let defaultSteps = 5
    /// Two of them on the iPhone's performance cores and two on its efficiency cores.
    public static let defaultThreads = 4

    /// The model's output rate, from its config: 44.1 kHz.
    public let sampleRate: Int
    /// Denoising steps. More is cleaner and slower. Heard back by Gemma on the Mac, 5 steps
    /// came through as well as the example's 8 in every language, in two thirds of the time
    /// (0.17 s a second of audio, against 0.26), and 4 lost two of the seven Japanese sentences.
    public let steps: Int
    /// Above 1 speaks faster. 1.05 is the example's default.
    public let speed: Float

    // What makes `@unchecked Sendable` safe: after `init` these are only read, and the
    // sessions are only run on `queue`.
    private let durationPredictor: ORTSession
    private let textEncoder: ORTSession
    private let vectorEstimator: ORTSession
    private let vocoder: ORTSession
    private let characterIDs: [Int64]
    private let style: Style
    private let latentChannels: Int
    private let samplesPerLatent: Int
    private let queue = DispatchQueue(label: "SupertonicVoice", qos: .userInitiated)

    /// - Parameters:
    ///   - modelDirectory: holds `ModelCatalog.supertonic`'s files, verified by `ModelStore`.
    ///   - voice: one of `voiceNames`.
    public init(
        modelDirectory: URL,
        voice: String = SupertonicVoice.defaultVoice,
        steps: Int = SupertonicVoice.defaultSteps,
        speed: Float = 1.05,
        threads: Int = SupertonicVoice.defaultThreads
    ) throws {
        let paths = try Self.checkedPaths(of: ModelCatalog.supertonic.files, in: modelDirectory)
        func url(_ name: String) throws -> URL {
            guard let path = paths[name] else { throw SupertonicError.missingFile(name) }
            return URL(fileURLWithPath: path)
        }
        let config = try Self.decode(Config.self, from: url("tts.json"), name: "tts.json")
        characterIDs = try Self.decode([Int64].self, from: url("unicode_indexer.json"), name: "unicode_indexer.json")
        style = try Style(voice: Self.decode(VoiceFile.self, from: url("\(voice).json"), name: "\(voice).json"))
        sampleRate = config.ae.sample_rate
        latentChannels = config.ttl.latent_dim * config.ttl.chunk_compress_factor
        samplesPerLatent = config.ae.base_chunk_size * config.ttl.chunk_compress_factor
        self.steps = steps
        self.speed = speed
        durationPredictor = try ORTSession(model: url("duration_predictor.onnx"), threads: threads)
        textEncoder = try ORTSession(model: url("text_encoder.onnx"), threads: threads)
        vectorEstimator = try ORTSession(model: url("vector_estimator.onnx"), threads: threads)
        vocoder = try ORTSession(model: url("vocoder.onnx"), threads: threads)
    }

    public func synthesize(_ text: String, language: Language) async throws -> SynthesizedAudio {
        guard let tag = Self.languageTags[language] else { throw SupertonicError.noLanguage(language) }
        let pieces = Self.pieces(of: Self.spokenText(text, language: language), limit: language == .japanese ? 120 : 300)
        return try await withCheckedThrowingContinuation { continuation in
            queue.async { [self] in
                continuation.resume(with: Result { try speak(pieces, tag: tag) })
            }
        }
    }

    /// Speaks the pieces in order, with 0.3 s between them, as the example does. Runs on `queue`.
    private func speak(_ pieces: [String], tag: String) throws -> SynthesizedAudio {
        var samples: [Float] = []
        for piece in pieces {
            if !samples.isEmpty {
                samples += [Float](repeating: 0, count: sampleRate * 3 / 10)
            }
            samples += try infer(piece, tag: tag)
        }
        guard !samples.isEmpty else { throw SupertonicError.noAudio }
        return SynthesizedAudio(samples: samples, sampleRate: sampleRate)
    }

    /// One piece's audio: its length, the text's embedding, `steps` rounds of denoising from
    /// random noise, then the vocoder.
    private func infer(_ text: String, tag: String) throws -> [Float] {
        let ids = Self.prepared(text, tag: tag).unicodeScalars.map { scalar in
            Int(scalar.value) < characterIDs.count ? characterIDs[Int(scalar.value)] : -1
        }
        let textIDs = try ORTTensor(ids, shape: [1, ids.count])
        let textMask = try ORTTensor([Float](repeating: 1, count: ids.count), shape: [1, 1, ids.count])
        let styleText = try style.textTensor()

        let predicted = try durationPredictor.run(
            ["text_ids": textIDs, "style_dp": style.durationTensor(), "text_mask": textMask],
            output: "duration"
        )
        guard let rawSeconds = predicted.values.first, rawSeconds > 0 else { throw SupertonicError.noAudio }
        let seconds = rawSeconds / speed

        let embedding = try textEncoder.run(
            ["text_ids": textIDs, "style_ttl": styleText, "text_mask": textMask],
            output: "text_emb"
        )
        let textEmbedding = try ORTTensor(embedding.values, shape: embedding.shape)

        let sampleCount = Int(seconds * Float(sampleRate))
        let frames = max((sampleCount + samplesPerLatent - 1) / samplesPerLatent, 1)
        var latent = Self.noise(count: latentChannels * frames)
        let latentMask = try ORTTensor([Float](repeating: 1, count: frames), shape: [1, 1, frames])
        let totalSteps = try ORTTensor([Float(steps)], shape: [1])
        for step in 0..<steps {
            let denoised = try vectorEstimator.run([
                "noisy_latent": ORTTensor(latent, shape: [1, latentChannels, frames]),
                "text_emb": textEmbedding,
                "style_ttl": styleText,
                "latent_mask": latentMask,
                "text_mask": textMask,
                "current_step": ORTTensor([Float(step)], shape: [1]),
                "total_step": totalSteps,
            ], output: "denoised_latent")
            latent = denoised.values
        }

        let wav = try vocoder.run(["latent": ORTTensor(latent, shape: [1, latentChannels, frames])], output: "wav_tts")
        return Array(wav.values.prefix(sampleCount))
    }

    // MARK: Text

    /// The example's preprocessing: compatibility decomposition (NFKD), no emoji, plain dashes
    /// and quotes, no stray brackets or symbols, tidy spaces, a closing mark, and the language
    /// tag around it all.
    static func prepared(_ text: String, tag: String) -> String {
        var text = String(String.UnicodeScalarView(text.decomposedStringWithCompatibilityMapping.unicodeScalars.filter { !isEmoji($0) }))
        for (old, new) in replacements {
            text = text.replacingOccurrences(of: old, with: new)
        }
        for mark in [",", ".", "!", "?", ";", ":", "'"] {
            text = text.replacingOccurrences(of: " " + mark, with: mark)
        }
        for quote in ["\"", "'", "`"] {
            while text.contains(quote + quote) {
                text = text.replacingOccurrences(of: quote + quote, with: quote)
            }
        }
        text = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        if let last = text.last, !closingMarks.contains(last) {
            text += "."
        }
        return "<\(tag)>\(text)</\(tag)>"
    }

    private static let replacements: [(String, String)] = [
        ("–", "-"), ("‑", "-"), ("—", "-"), ("_", " "),
        ("\u{201C}", "\""), ("\u{201D}", "\""), ("\u{2018}", "'"), ("\u{2019}", "'"), ("´", "'"), ("`", "'"),
        ("[", " "), ("]", " "), ("|", " "), ("/", " "), ("#", " "), ("→", " "), ("←", " "),
        ("♥", ""), ("☆", ""), ("♡", ""), ("©", ""), ("\\", ""),
        ("@", " at "), ("e.g.,", "for example, "), ("i.e.,", "that is, "),
    ]

    /// What can end the text without a period being added.
    private static let closingMarks: Set<Character> = [
        ".", "!", "?", ";", ":", ",", "'", "\"", "\u{201C}", "\u{201D}", "\u{2018}", "\u{2019}", ")", "]", "}", "…",
        "。", "」", "』", "】", "〉", "》", "›", "»",
    ]

    private static func isEmoji(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x1F600...0x1F64F, 0x1F300...0x1F5FF, 0x1F680...0x1F6FF, 0x1F700...0x1F77F, 0x1F780...0x1F7FF,
             0x1F800...0x1F8FF, 0x1F900...0x1F9FF, 0x1FA00...0x1FA6F, 0x1FA70...0x1FAFF, 0x2600...0x26FF,
             0x2700...0x27BF, 0x1F1E6...0x1F1FF:
            true
        default:
            false
        }
    }

    /// What the voice is asked to say for `text`: times ("7:45") and whole numbers ("25",
    /// "3,500") written out in `language`, as "siete cuarenta y cinco" and "venticinque". A
    /// decimal, or a number grouped with another language's separator, is left to the model,
    /// since "3.500" is 3500 in Italian and 3.5 in English.
    ///
    /// Japanese and French are left as they are: heard back by Gemma, their digits came through
    /// every time, and "sept heures quarante-cinq" written out came back as "septembre" or "16h45".
    static func spokenText(_ text: String, language: Language) -> String {
        guard let identifier = numberLocales[language] else { return text }
        let locale = Locale(identifier: identifier)
        let formatter = NumberFormatter()
        formatter.locale = locale
        formatter.numberStyle = .spellOut
        func words(_ digits: Substring) -> String {
            guard let value = Int(digits), let spelled = formatter.string(from: NSNumber(value: value)) else {
                return String(digits)
            }
            // Some languages break long words with soft hyphens: "venti\u{AD}cinque".
            return spelled.replacingOccurrences(of: "\u{AD}", with: "")
        }
        let grouping = locale.groupingSeparator ?? ","
        var spoken = ""
        var rest = text[...]
        while let match = rest.firstMatch(of: #/(?<hour>\d{1,2}):(?<minute>[0-5]\d)(?![\d:])|(?<number>\d+(?:[.,\u{A0}\u{202F}]\d+)*)/#) {
            spoken += rest[..<match.range.lowerBound]
            if let hour = match.output.hour, let minute = match.output.minute {
                // The hour, then the minutes: "seven forty-five", "sette quarantacinque".
                spoken += minute == "00" ? words(hour) : "\(words(hour)) \(words(minute))"
            } else if let number = match.output.number {
                spoken += isWholeNumber(number, grouping: grouping) ? words(Substring(number.filter(\.isNumber))) : String(number)
            }
            rest = rest[match.range.upperBound...]
        }
        return spoken + rest
    }

    /// Digits alone, or digits grouped in threes by `grouping`.
    private static func isWholeNumber(_ number: Substring, grouping: String) -> Bool {
        let groups = number.split(whereSeparator: { !$0.isNumber })
        guard groups.count > 1 else { return true }
        let separators = Set(number.filter { !$0.isNumber }.map(String.init))
        return separators == [grouping] && groups.first!.count <= 3 && groups.dropFirst().allSatisfy { $0.count == 3 }
    }

    /// The locales numbers are written out in: every language but Japanese and French. Malay's
    /// number words are Indonesian's too.
    private static let numberLocales: [Language: String] = [
        .english: "en_US", .spanish: "es_MX", .hindi: "hi_IN", .italian: "it_IT", .malay: "ms_MY",
    ]

    /// `text` in pieces of at most `limit` characters, the model's comfortable length (120 for
    /// Japanese). The pipeline sends a sentence or two, so this is nearly always one piece.
    /// Longer text breaks after the last comma or space that fits, or at the limit.
    static func pieces(of text: String, limit: Int) -> [String] {
        var pieces: [String] = []
        var rest = Substring(text.trimmingCharacters(in: .whitespacesAndNewlines))
        while rest.count > limit {
            let window = rest.prefix(limit)
            let cut = window.lastIndex(where: { ",、，;".contains($0) }).map { rest.index(after: $0) }
                ?? window.lastIndex(where: \.isWhitespace)
                ?? window.endIndex
            let piece = rest[..<cut].trimmingCharacters(in: .whitespaces)
            if !piece.isEmpty { pieces.append(piece) }
            rest = rest[cut...].drop(while: \.isWhitespace)
        }
        if !rest.isEmpty { pieces.append(String(rest)) }
        return pieces
    }

    // MARK: Model files

    /// Gaussian noise, by the Box-Muller transform, as the example draws it.
    private static func noise(count: Int) -> [Float] {
        (0..<count).map { _ in
            let u1 = Float.random(in: 0.0001...1)
            let u2 = Float.random(in: 0...1)
            return (-2 * log(u1)).squareRoot() * cos(2 * .pi * u2)
        }
    }

    /// Checks that each file exists at its pinned size and returns where each one is, by name.
    private static func checkedPaths(of files: [ModelFile], in directory: URL) throws -> [String: String] {
        var paths: [String: String] = [:]
        for file in files {
            let url = directory.appendingPathComponent(file.name).resolvingSymlinksInPath()
            guard FileManager.default.fileExists(atPath: url.path),
                  let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber
            else { throw SupertonicError.missingFile(file.name) }
            guard size.int64Value == file.size else {
                throw SupertonicError.wrongSize(file.name, expected: file.size, actual: size.int64Value)
            }
            paths[file.name] = url.path
        }
        return paths
    }

    private static func decode<T: Decodable>(_ type: T.Type, from url: URL, name: String) throws -> T {
        do {
            return try JSONDecoder().decode(type, from: Data(contentsOf: url))
        } catch {
            throw SupertonicError.badFile(name)
        }
    }

    /// The parts of tts.json the inference needs.
    private struct Config: Decodable {
        struct AE: Decodable {
            let sample_rate: Int
            let base_chunk_size: Int
        }

        struct TTL: Decodable {
            let chunk_compress_factor: Int
            let latent_dim: Int
        }

        let ae: AE
        let ttl: TTL
    }

    /// A voice file: its two style tensors, each with its shape.
    private struct VoiceFile: Decodable {
        struct Tensor: Decodable {
            let data: [[[Float]]]
            let dims: [Int]
        }

        let style_ttl: Tensor
        let style_dp: Tensor
    }

    /// A voice's style, flattened, ready to become tensors.
    private struct Style {
        let text: [Float]
        let textShape: [Int]
        let duration: [Float]
        let durationShape: [Int]

        init(voice: VoiceFile) throws {
            text = voice.style_ttl.data.flatMap { $0.flatMap { $0 } }
            textShape = voice.style_ttl.dims
            duration = voice.style_dp.data.flatMap { $0.flatMap { $0 } }
            durationShape = voice.style_dp.dims
            guard textShape.reduce(1, *) == text.count, durationShape.reduce(1, *) == duration.count else {
                throw SupertonicError.badFile("voice style")
            }
        }

        func textTensor() throws -> ORTTensor { try ORTTensor(text, shape: textShape) }
        func durationTensor() throws -> ORTTensor { try ORTTensor(duration, shape: durationShape) }
    }
}
