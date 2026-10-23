import Foundation
import GemmaEngine
import SupertonicEngine
import TranslatorCore

/// The two engines, loaded once and shared by every session and by Diagnostics. A
/// session makes its own pipeline around them.
struct Engines: Sendable {
    let model: LiteRTGemmaModel
    let voice: SupertonicVoice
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

    /// Creates the Supertonic voice. It's synchronous and loads about 400 MB, so it runs off
    /// the caller's actor. `directory` must hold files that `ModelStore` has verified.
    ///
    /// Launched with `-voiceSteps <n>` or `-voiceThreads <n>`, it uses those instead of the
    /// voice's defaults, so they can be measured on the phone.
    static func makeVoice(directory: URL) async throws -> (voice: SupertonicVoice, seconds: Double) {
        let start = ContinuousClock.now
        let steps = UserDefaults.standard.integer(forKey: "voiceSteps")
        let threads = UserDefaults.standard.integer(forKey: "voiceThreads")
        let voice = try await Task.detached(priority: .userInitiated) {
            try SupertonicVoice(
                modelDirectory: directory,
                steps: steps > 0 ? steps : SupertonicVoice.defaultSteps,
                threads: threads > 0 ? threads : SupertonicVoice.defaultThreads
            )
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

