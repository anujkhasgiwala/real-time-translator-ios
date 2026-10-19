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
    /// Streams the model's raw text for one phrase. `audioWAV` is a complete mono
    /// 16-bit WAV file, at 16 kHz in the app.
    ///
    /// It's called on the pipeline's actor, so it must return at once and do the work
    /// inside the stream. Ending the stream early, because the consumer is cancelled or
    /// drops it, must stop generation: wire the stream's `onTermination` to the engine.
    func translate(audioWAV: Data, systemPrompt: String, userPrompt: String) -> AsyncThrowingStream<String, Error>
}

/// Turns one sentence into speech. It's called one sentence at a time and needn't
/// support cancellation; a stopped pipeline drops the result.
public protocol SpeechSynthesizer: Sendable {
    func synthesize(_ text: String, language: Language) async throws -> SynthesizedAudio
}
