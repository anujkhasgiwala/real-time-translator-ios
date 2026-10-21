import Foundation
import GemmaEngine
import KokoroEngine
import TranslatorCore

/// The two engines, loaded once and shared by every session and by Diagnostics. A
/// session makes its own pipeline around them.
struct Engines: Sendable {
    let model: LiteRTGemmaModel
    let voice: SherpaKokoroVoice
    /// The model file's name, for Diagnostics' records.
    let modelName: String
    let modelLoadSeconds: Double
    let voiceLoadSeconds: Double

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
