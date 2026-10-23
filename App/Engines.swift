import Foundation
import GemmaEngine
import KokoroEngine
import TranslatorCore

/// The two engines, loaded once and shared by every session and by Diagnostics. A
/// session makes its own pipeline around them.
struct Engines: Sendable {
    let model: LiteRTGemmaModel
    let voice: SherpaKokoroVoice
    /// The iPhone's own voices, for the languages Kokoro can't speak.
    let systemVoice: SystemVoice
    /// The model file's name, for Diagnostics' records.
    let modelName: String
    let modelLoadSeconds: Double
    let voiceLoadSeconds: Double

    /// What a session speaks with.
    var speech: Voices {
        Voices(kokoro: voice, system: systemVoice)
    }

    /// The phone runs Gemma on the GPU, with LiteRT-LM's defaults otherwise.
    static let gemmaSettings: LiteRTGemmaModel.Settings = {
        var settings = LiteRTGemmaModel.Settings()
        settings.backend = .gpu
        return settings
    }()

    /// Creates the Kokoro voice. It's synchronous and loads about 330 MB, so it runs off
    /// the caller's actor.
    ///
    /// `kokoroDirectory` must hold files that `ModelStore` has verified: sherpa-onnx ends
    /// the process on some corrupt files instead of throwing. espeak-ng starts once per
    /// process, with the first voice's `espeakData`.
    static func makeVoice(kokoroDirectory: URL, espeakData: URL) async throws -> (voice: SherpaKokoroVoice, seconds: Double) {
        let start = ContinuousClock.now
        let voice = try await Task.detached(priority: .userInitiated) {
            try SherpaKokoroVoice(modelDirectory: kokoroDirectory, espeakData: espeakData)
        }.value
        return (voice, start.duration(to: .now).asSeconds)
    }

    /// Loads Gemma. The first load on a phone takes about 2 minutes, while LiteRT-LM
    /// builds its GPU cache in `cacheDirectory`; later loads take seconds.
    static func loadModel(
        _ modelURL: URL,
        cacheDirectory: URL,
        settings: LiteRTGemmaModel.Settings = gemmaSettings
    ) async throws -> (model: LiteRTGemmaModel, seconds: Double) {
        let start = ContinuousClock.now
        let model = try await LiteRTGemmaModel.load(modelURL: modelURL, cacheDirectory: cacheDirectory, settings: settings)
        return (model, start.duration(to: .now).asSeconds)
    }
}

/// Kokoro for the languages it has a voice for, and the iPhone's own voice for the rest:
/// Japanese and Malay (see `SystemVoice`).
struct Voices: SpeechSynthesizer {
    let kokoro: SherpaKokoroVoice
    let system: SystemVoice

    func synthesize(_ text: String, language: Language) async throws -> SynthesizedAudio {
        if Self.usesKokoro(language) {
            return try await kokoro.synthesize(text, language: language)
        }
        return try await system.synthesize(text, language: language)
    }

    /// Loads the iPhone's voice for `language`, when it's the one that speaks it, so the
    /// first phrase doesn't wait for it. Kokoro is loaded already.
    func prepare(_ language: Language) {
        guard !Self.usesKokoro(language) else { return }
        system.prepare(language)
    }

    private static func usesKokoro(_ language: Language) -> Bool {
        SherpaKokoroVoice.voices[language] != nil
    }
}
