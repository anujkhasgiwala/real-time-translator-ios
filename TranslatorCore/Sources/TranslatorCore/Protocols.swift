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
