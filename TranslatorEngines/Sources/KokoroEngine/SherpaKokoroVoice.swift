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
    /// `SherpaKokoroVoice.voices` has no voice for this language.
    case noVoice(Language)
    /// Synthesis produced no audio.
    case noAudio
}

/// Kokoro (kokoro-multi-lang-v1_0, fp32) through sherpa-onnx 1.13.8, as the
/// pipeline's `SpeechSynthesizer`.
///
/// - **`modelDirectory` must be a verified one.** Pass a directory that `ModelStore` has
///   verified by size and SHA-256 (`isReady`). `init` only checks that each file exists
///   at its pinned size, which catches missing and truncated files and nothing else. A
///   corrupt file of the right size gets through, and sherpa-onnx 1.13.8 ends the process
///   on some of those instead of returning an error: a `model.onnx` that ONNX Runtime
///   can't parse (an uncaught `Ort::Exception`) and espeak-ng data that fails its version
///   check. A `voices.bin` of the wrong size ends it too, but the size check stops that
///   one. A missing file is no threat to the process: `init` throws `missingFile`, and
///   sherpa-onnx itself would only return no engine, which is `engineFailed`.
/// - **One engine for all languages.** The engine is created with `lang: "en-us"`.
///   Each call picks its espeak-ng language and Kokoro speaker through `extra["lang"]`
///   and `sid`.
/// - **Long text is spoken in pieces.** sherpa-onnx ends the process on a long run of
///   words with no sentence punctuation, so text over `maxPieceLength` characters is
///   split and the audio joined. A normal sentence goes through whole, in one call.
/// - **Synthesis runs on its own serial queue.** It's synchronous and takes about a
///   second per sentence, so it stays off the caller's executor, one sentence at a time.
/// - **Create one voice and share it.** Every voice loads its own copy of the model, about
///   330 MB. espeak-ng starts once per process, with the first voice's `espeakData` path,
///   and the paths of later voices are ignored.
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

    /// The voice for `language`. A language that `voices` lacks gets `noVoice`, not
    /// `noAudio`, so a missing voice can be told from a failed synthesis. The tests pass a
    /// smaller table.
    static func voice(for language: Language, in voices: [Language: Voice] = SherpaKokoroVoice.voices) throws -> Voice {
        guard let voice = voices[language] else { throw KokoroError.noVoice(language) }
        return voice
    }

    /// Files espeak-ng can't start without.
    static let requiredEspeakFiles = ["phontab", "phonindex", "phondata", "intonations"]

    // What makes `@unchecked Sendable` safe: after `init`, `tts` is only touched on `queue`.
    private let tts: SherpaOnnxOfflineTtsWrapper
    private let queue = DispatchQueue(label: "SherpaKokoroVoice", qos: .userInitiated)

    /// - Parameters:
    ///   - modelDirectory: holds `ModelCatalog.kokoro`'s files (model.onnx, voices.bin,
    ///     tokens.txt), verified by `ModelStore`.
    ///   - espeakData: the espeak-ng-data folder, bundled with the app. Only the four
    ///     files espeak-ng can't start without are looked for, by name. Only the first
    ///     voice's path counts: espeak-ng starts once per process.
    public init(modelDirectory: URL, espeakData: URL, threads: Int = 2) throws {
        // The engine loads the paths that passed the check, found by the catalog's file
        // names, so what it loads is what was checked.
        let paths = try Self.checkedPaths(of: ModelCatalog.kokoro.files, in: modelDirectory)
        func path(_ name: String) throws -> String {
            guard let path = paths[name] else { throw KokoroError.missingFile(name) }
            return path
        }
        let modelPath = try path("model.onnx")
        let voicesPath = try path("voices.bin")
        let tokensPath = try path("tokens.txt")
        for name in Self.requiredEspeakFiles
        where !FileManager.default.fileExists(atPath: espeakData.appendingPathComponent(name).path) {
            throw KokoroError.missingFile("espeak-ng-data/\(name)")
        }

        // sherpa's config holds C string pointers that live only until the
        // autorelease pool drains, so the engine is created inside the same pool.
        let tts = autoreleasepool {
            let kokoro = sherpaOnnxOfflineTtsKokoroModelConfig(
                model: modelPath,
                voices: voicesPath,
                tokens: tokensPath,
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

    /// Checks that each file exists at its pinned size and returns where each one is, by
    /// name.
    ///
    /// Links are followed, as sherpa-onnx follows them: `attributesOfItem` would measure
    /// the link itself, a few dozen bytes. A link to nowhere counts as a missing file.
    private static func checkedPaths(of files: [ModelFile], in directory: URL) throws -> [String: String] {
        var paths: [String: String] = [:]
        for file in files {
            let url = directory.appendingPathComponent(file.name).resolvingSymlinksInPath()
            guard FileManager.default.fileExists(atPath: url.path),
                  let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber
            else { throw KokoroError.missingFile(file.name) }
            guard size.int64Value == file.size else {
                throw KokoroError.wrongSize(file.name, expected: file.size, actual: size.int64Value)
            }
            paths[file.name] = url.path
        }
        return paths
    }

    public func synthesize(_ text: String, language: Language) async throws -> SynthesizedAudio {
        try await synthesize(text, voice: Self.voice(for: language))
    }

    /// `synthesize(_:language:)` with the voice chosen by the caller. The tests use it to
    /// speak one text with two espeak-ng languages.
    func synthesize(_ text: String, voice: Voice) async throws -> SynthesizedAudio {
        let pieces = Self.pieces(of: text)
        return try await withCheckedThrowingContinuation { continuation in
            queue.async { [self] in
                continuation.resume(with: Result { try speak(pieces, voice: voice) })
            }
        }
    }

    /// Speaks the pieces in order and joins their samples. Runs on `queue`.
    private func speak(_ pieces: [String], voice: Voice) throws -> SynthesizedAudio {
        var samples: [Float] = []
        var sampleRate = 0
        for piece in pieces {
            let generated = autoreleasepool {
                tts.generateWithConfig(
                    text: piece,
                    config: SherpaOnnxGenerationConfigSwift(speed: 1.0, sid: voice.speaker, extra: ["lang": voice.language]),
                    callback: nil,
                    arg: nil
                )
            }
            guard generated.audio != nil, generated.n > 0 else { throw KokoroError.noAudio }
            sampleRate = Int(generated.sampleRate)
            samples += generated.samples
        }
        guard !samples.isEmpty else { throw KokoroError.noAudio }
        return SynthesizedAudio(samples: samples, sampleRate: sampleRate)
    }

    /// The most characters sent to sherpa-onnx in one call. Longer text is spoken in pieces.
    ///
    /// sherpa-onnx 1.13.8 turns text into phonemes and cuts them into chunks of at most
    /// 509 tokens, then merges a last chunk of fewer than 5 tokens into the one before it
    /// without checking the size. A merged chunk of 510 tokens or more is more than the
    /// model takes (`style_dim=510,1,256`), and `OfflineTtsKokoroModel::Run` ends the
    /// process: `if (len >= dim0) SHERPA_ONNX_EXIT(-1)`, after it logs "Bad things
    /// happened! 510 vs 510". The pipeline already splits at sentence ends, so only
    /// run-on text gets there, with hundreds of characters and no `.!?`.
    ///
    /// 150 is a heuristic, not a guarantee. A character is about one token in English,
    /// Spanish, French and Italian, about two in Hindi, and three or four in digits, which
    /// are spoken as words. So it leaves a wide margin for ordinary text in every language,
    /// but not for a long run of numbers.
    static let maxPieceLength = 150

    /// Splits `text` into pieces of at most `limit` characters, to be spoken in order.
    ///
    /// Text within the limit, the normal case, comes back unchanged as one piece. Longer
    /// text breaks after the last `,`, `;` or `:` that fits, which keeps the mark, and so
    /// the pause, with the piece before it. Failing that, it breaks at the last space that
    /// fits, and failing that, inside a word that's longer than `limit`. Pieces are trimmed,
    /// so none is empty. A mark counts only before whitespace, so "10:30" and "1,000" stay whole.
    static func pieces(of text: String, limit: Int = maxPieceLength) -> [String] {
        precondition(limit > 0, "a piece needs room for at least one character")
        let characters = Array(text)
        guard characters.count > limit else { return [text] }

        var pieces: [String] = []
        var start = 0
        while true {
            while start < characters.count, characters[start].isWhitespace { start += 1 }
            guard start < characters.count else { return pieces }
            let end = characters.count - start <= limit
                ? characters.count
                : breakPoint(in: characters, from: start, limit: limit)
            var last = end
            while characters[last - 1].isWhitespace { last -= 1 }
            pieces.append(String(characters[start..<last]))
            start = end
        }
    }

    /// Where the piece that begins at `start` ends, when more than `limit` characters remain.
    private static func breakPoint(in characters: [Character], from start: Int, limit: Int) -> Int {
        // A piece of exactly `limit` characters fits, so the whitespace it breaks at can be
        // the one right after it.
        let candidates = (start + 1)...(start + limit)
        let clause = candidates.last { characters[$0].isWhitespace && clauseMarks.contains(characters[$0 - 1]) }
        return clause ?? candidates.last { characters[$0].isWhitespace } ?? start + limit
    }

    private static let clauseMarks: Set<Character> = [",", ";", ":"]
}
