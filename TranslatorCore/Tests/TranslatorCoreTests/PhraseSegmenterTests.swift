import Testing
import TranslatorCore

/// 100 ms chunks at 16 kHz, like the app's capture converter produces.
private let chunkSize = 1600
/// Constant amplitude with RMS ≈ 0.1, comfortably above the 0.01 threshold.
private let loud: Int16 = 3277

private func tone(_ amplitude: Int16, ms: Int) -> [[Int16]] {
    Array(repeating: Array(repeating: amplitude, count: chunkSize), count: ms / 100)
}

private extension PhraseSegmenter.Event {
    /// A finished phrase's samples, or nil for any other event.
    var phrase: [Int16]? {
        switch self {
        case .phrase(let samples): samples
        default: nil
        }
    }
}

/// The finished phrases among what the chunks produced.
private func feed(_ segmenter: inout PhraseSegmenter, _ chunks: [[Int16]]) -> [[Int16]] {
    chunks.flatMap { segmenter.process($0) }.compactMap(\.phrase)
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

    @Test func pausesCountTowardTheCap() {
        var segmenter = PhraseSegmenter()
        // 300 ms of speech, then a 300 ms pause, repeated: the hang never fires, and the
        // pauses count toward the 8 s, as in the web UI, so the 80th chunk (speech) cuts it.
        let cycle = tone(loud, ms: 300) + tone(0, ms: 300)
        let phrases = feed(&segmenter, Array(repeating: cycle, count: 14).flatMap { $0 })
        #expect(phrases.count == 1)
        #expect(phrases.first?.count == 80 * chunkSize)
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
        #expect(segmenter.flush()?.phrase?.count == 3 * chunkSize)
        #expect(segmenter.flush() == nil)
        #expect(!segmenter.isCapturing)
    }

    @Test func discardDropsThePhraseInProgress() {
        var segmenter = PhraseSegmenter()
        _ = feed(&segmenter, tone(loud, ms: 300))
        #expect(segmenter.discard() == nil)   // nothing was offered early, so nothing to withdraw
        #expect(segmenter.flush() == nil)
    }

    @Test func thresholdIsConfigurable() {
        var segmenter = PhraseSegmenter(configuration: .init(silenceThreshold: 0.2))
        #expect(feed(&segmenter, tone(loud, ms: 500) + tone(0, ms: 400)).isEmpty)
        #expect(!segmenter.isCapturing)
    }

    @Test func capFollowsTheRealChunkLength() {
        var segmenter = PhraseSegmenter()
        // 1000 samples = 62.5 ms, so 8 s is exactly 128 chunks.
        let chunk = [Int16](repeating: loud, count: 1000)
        let phrases = (0..<130).flatMap { _ in segmenter.process(chunk) }.compactMap(\.phrase)
        #expect(phrases.first?.count == 128_000)
    }

    @Test func silenceHangFollowsTheRealChunkLength() {
        var segmenter = PhraseSegmenter()
        _ = segmenter.process([Int16](repeating: loud, count: chunkSize))
        // 24 samples = 1.5 ms, so the 267th silent chunk passes 400 ms (6,400 samples).
        let silence = [Int16](repeating: 0, count: 24)
        let endingChunk = (1...300).first { _ in segmenter.process(silence).contains { $0.phrase != nil } }
        #expect(endingChunk == 267)
    }

    @Test func loudnessExactlyAtTheThresholdCountsAsSpeech() {
        // 16384 / 32768 = 0.5 exactly, so the chunk's RMS equals the threshold.
        var segmenter = PhraseSegmenter(configuration: .init(silenceThreshold: 0.5))
        #expect(segmenter.process(Array(repeating: 16384, count: chunkSize)).isEmpty)
        #expect(segmenter.isCapturing)                          // the per-chunk test is >=
        #expect(segmenter.flush()?.phrase?.count == chunkSize)  // the whole-phrase gate is >=
    }
}
