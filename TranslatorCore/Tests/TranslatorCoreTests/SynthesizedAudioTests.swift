import Testing
import TranslatorCore

@Suite struct SynthesizedAudioTests {
    @Test func printsItsLengthInsteadOfItsSamples() {
        let audio = SynthesizedAudio(samples: [Float](repeating: 0.5, count: 44_160), sampleRate: 24_000)
        #expect(audio.durationSeconds == 1.84)
        #expect(audio.description == "1.84 s at 24000 Hz")
        // Events print their audio the same way, e.g. in Diagnostics logs.
        let chunk = SpeechChunk(phraseID: 1, sentenceIndex: 0, text: "uno.", audio: audio, synthesisSeconds: 0.1)
        let printed = String(describing: PipelineEvent.speech(chunk))
        #expect(printed.contains("audio: 1.84 s at 24000 Hz"))
        #expect(!printed.contains("0.5, 0.5"))
    }
}
