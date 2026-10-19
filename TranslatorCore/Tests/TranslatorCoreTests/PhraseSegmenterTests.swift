import Testing
@testable import TranslatorCore

/// 100 ms chunks at 16 kHz, like the app's capture converter produces.
private let chunkSize = 1600
/// Constant amplitude with RMS ≈ 0.1, comfortably above the 0.01 threshold.
private let loud: Int16 = 3277

private func tone(_ amplitude: Int16, ms: Int) -> [[Int16]] {
    Array(repeating: Array(repeating: amplitude, count: chunkSize), count: ms / 100)
}

private func feed(_ segmenter: inout PhraseSegmenter, _ chunks: [[Int16]]) -> [[Int16]] {
    chunks.compactMap { segmenter.process($0) }
}

@Suite struct PhraseSegmenterTests {
    @Test func defaultsMatchTheWebUI() {
        let configuration = PhraseSegmenter.Configuration()
        #expect(configuration.sampleRate == 16_000)
        #expect(configuration.silenceThreshold == 0.01)
        #expect(configuration.silenceHangMs == 400)
        #expect(configuration.maxPhraseMs == 8_000)
    }

    @Test func leadingSilenceIsIgnored() {
        var segmenter = PhraseSegmenter()
        #expect(feed(&segmenter, tone(0, ms: 1000)).isEmpty)
        #expect(!segmenter.isCapturing)
    }

    @Test func fourHundredMillisecondsOfSilenceEndsAPhrase() {
        var segmenter = PhraseSegmenter()
        #expect(feed(&segmenter, tone(loud, ms: 500) + tone(0, ms: 300)).isEmpty)
        #expect(segmenter.isCapturing)
        let phrases = feed(&segmenter, tone(0, ms: 100))
        #expect(phrases.count == 1)
        #expect(phrases.first?.count == 9 * chunkSize)   // 500 ms of speech + 400 ms of trailing silence
        #expect(!segmenter.isCapturing)
    }

    @Test func speechResumingBeforeTheHangStaysOnePhrase() {
        var segmenter = PhraseSegmenter()
        let phrases = feed(
            &segmenter,
            tone(loud, ms: 300) + tone(0, ms: 300) + tone(loud, ms: 300) + tone(0, ms: 400)
        )
        #expect(phrases.count == 1)
        #expect(phrases.first?.count == 13 * chunkSize)
    }

    @Test func eightSecondsOfUnbrokenSpeechIsCut() {
        var segmenter = PhraseSegmenter()
        let phrases = feed(&segmenter, tone(loud, ms: 8000))
        #expect(phrases.count == 1)
        #expect(phrases.first?.count == 80 * chunkSize)
        // Speech that keeps going starts a new phrase.
        #expect(feed(&segmenter, tone(loud, ms: 100)).isEmpty)
        #expect(segmenter.isCapturing)
    }

    @Test func aQuietPhraseIsDropped() {
        var segmenter = PhraseSegmenter()
        // One chunk just above the threshold (≈0.011), then the hang: overall RMS ≈ 0.005.
        #expect(feed(&segmenter, tone(361, ms: 100) + tone(0, ms: 400)).isEmpty)
        #expect(!segmenter.isCapturing)
    }

    @Test func flushEndsThePhraseInProgress() {
        var segmenter = PhraseSegmenter()
        _ = feed(&segmenter, tone(loud, ms: 300))
        #expect(segmenter.flush()?.count == 3 * chunkSize)
        #expect(segmenter.flush() == nil)
        #expect(!segmenter.isCapturing)
    }

    @Test func resetDropsThePhraseInProgress() {
        var segmenter = PhraseSegmenter()
        _ = feed(&segmenter, tone(loud, ms: 300))
        segmenter.reset()
        #expect(segmenter.flush() == nil)
    }

    @Test func thresholdIsConfigurable() {
        var segmenter = PhraseSegmenter(configuration: .init(silenceThreshold: 0.2))
        #expect(feed(&segmenter, tone(loud, ms: 500) + tone(0, ms: 400)).isEmpty)
        #expect(!segmenter.isCapturing)
    }
}
