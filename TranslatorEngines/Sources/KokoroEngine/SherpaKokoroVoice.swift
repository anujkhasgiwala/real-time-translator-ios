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
