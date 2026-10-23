@preconcurrency import AVFoundation
import os
import TranslatorCore

enum SystemVoiceError: LocalizedError {
    case noVoice(Language)
    case noAudio

    var errorDescription: String? {
        switch self {
        case let .noVoice(language): "This iPhone has no \(language.rawValue) voice."
        case .noAudio: "The iPhone's voice produced no audio for this text."
        }
    }
}

/// The iPhone's own voices (AVSpeechSynthesizer), for the languages Kokoro can't speak, as
/// the pipeline's `SpeechSynthesizer`. Like Kokoro, they run on the phone.
///
/// Why not Kokoro: sherpa-onnx 1.13.8 hands every kanji to Kokoro's Chinese lexicon, which the
/// app doesn't load, so it skips them ("今日はいい天気ですね" is spoken as "はいいですね"), and
/// Kokoro has no Malay voice. Spoken by Kokoro from kana (the system's reading of the kanji)
/// or with espeak-ng's Malay, and heard back by Gemma on the Mac, about half of the test
/// sentences came through, and none of the Japanese ones with a number. Spoken by Kyoko and
/// Amira, all 12 did, and so did their times and prices.
///
/// - **The best voice installed.** The highest quality comes first, so an Enhanced or Premium
///   voice downloaded in the iPhone's Settings, under Accessibility, is used once it's there,
///   and the compact one that comes with iOS until then. It's picked on first use, and the app
///   makes a new `SystemVoice` each time it loads the engines.
/// - **Rendered, then played like Kokoro.** `write(_:toBufferCallback:)` hands over the audio
///   instead of playing it, and it's converted to mono at `AudioEngine.playbackSampleRate`.
/// - **Driven from the main thread.** The synthesizer, the voices picked and the renders in
///   flight are only touched there. The audio arrives on whatever thread AVFoundation calls
///   back on, into a `Render` of its own.
final class SystemVoice: NSObject, SpeechSynthesizer, @unchecked Sendable {
    /// The voices' language, for each language they speak.
    static let locales: [Language: String] = [.japanese: "ja-JP", .malay: "ms-MY"]
    /// What `prepare(_:)` says.
    private static let warmUpText: [Language: String] = [.japanese: "はい。", .malay: "Ya."]
    /// How long an utterance's audio may take before the render ends with what has come.
    private static let timeout: TimeInterval = 10

    // What makes `@unchecked Sendable` safe: these three are only touched on the main thread.
    private let synthesizer = AVSpeechSynthesizer()
    private var voices: [Language: AVSpeechSynthesisVoice] = [:]
    private var pending: [(utterance: AVSpeechUtterance, render: Render)] = []

    override init() {
        super.init()
        synthesizer.delegate = self
    }

    func synthesize(_ text: String, language: Language) async throws -> SynthesizedAudio {
        let render = Render()
        return try await withCheckedThrowingContinuation { continuation in
            render.begin(continuation)
            DispatchQueue.main.async { [self] in
                speak(text, language: language, into: render)
            }
        }
    }

    /// Loads `language`'s voice, which takes a moment the first time, so the first phrase
    /// doesn't wait for it. What it says isn't played.
    func prepare(_ language: Language) {
        guard let text = Self.warmUpText[language] else { return }
        Task {
            let start = ContinuousClock.now
            _ = try? await synthesize(text, language: language)
            PerfLog.note("\(language.rawValue) voice ready in \(Format.seconds(start.duration(to: .now).asSeconds))")
        }
    }

    /// Starts rendering `text`. Main thread only.
    private func speak(_ text: String, language: Language, into render: Render) {
        guard let voice = voice(for: language) else {
            render.finish(throwing: SystemVoiceError.noVoice(language))
            return
        }
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = voice
        pending.append((utterance, render))
        synthesizer.write(utterance) { buffer in
            render.receive(buffer)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.timeout) { [weak self] in
            self?.pending.removeAll { $0.render === render }
            render.finish()
        }
    }

    /// The voice for `language`, picked the first time. Main thread only.
    private func voice(for language: Language) -> AVSpeechSynthesisVoice? {
        if let voice = voices[language] { return voice }
        guard let code = Self.locales[language], let voice = Self.bestVoice(for: code) else { return nil }
        voices[language] = voice
        PerfLog.note("\(language.rawValue) voice: \(voice.identifier)")
        return voice
    }

    /// The best voice installed for the BCP 47 `code`: the highest quality, then not one of
    /// the Eloquence voices (Eddy, Flo and the rest), which sound older, then a female voice,
    /// like Kokoro's. Novelty voices and the owner's Personal Voice are left out.
    private static func bestVoice(for code: String) -> AVSpeechSynthesisVoice? {
        let candidates = AVSpeechSynthesisVoice.speechVoices().filter {
            $0.language == code && $0.voiceTraits.isDisjoint(with: [.isNoveltyVoice, .isPersonalVoice])
        }
        return candidates.max { rank($0) < rank($1) } ?? AVSpeechSynthesisVoice(language: code)
    }

    private static func rank(_ voice: AVSpeechSynthesisVoice) -> Int {
        voice.quality.rawValue * 4
            + (voice.identifier.contains("eloquence") ? 0 : 2)
            + (voice.gender == .female ? 1 : 0)
    }

    /// The empty buffer that ends an utterance's audio normally comes before the delegate
    /// hears it has finished. If it didn't come, this ends the render, a moment later in case
    /// audio is still on its way.
    private func ended(_ utterance: AVSpeechUtterance) {
        let key = ObjectIdentifier(utterance)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
            guard let self, let index = pending.firstIndex(where: { ObjectIdentifier($0.utterance) == key }) else { return }
            pending.remove(at: index).render.finish()
        }
    }

    /// `samples`, mono at `rate`, converted to `AudioEngine.playbackSampleRate`.
    fileprivate static func resampled(_ samples: [Float], from rate: Double) -> [Float] {
        let target = Double(AudioEngine.playbackSampleRate)
        guard rate > 0, !samples.isEmpty else { return [] }
        guard rate != target else { return samples }
        guard let sourceFormat = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1),
              let targetFormat = AVAudioFormat(standardFormatWithSampleRate: target, channels: 1),
              let converter = AVAudioConverter(from: sourceFormat, to: targetFormat),
              let source = AVAudioPCMBuffer(pcmFormat: sourceFormat, frameCapacity: AVAudioFrameCount(samples.count)),
              let sourceChannel = source.floatChannelData?[0],
              let converted = AVAudioPCMBuffer(
                  pcmFormat: targetFormat,
                  frameCapacity: AVAudioFrameCount((Double(samples.count) * target / rate).rounded(.up)) + 64
              )
        else { return [] }
        samples.withUnsafeBufferPointer { sourceChannel.update(from: $0.baseAddress!, count: $0.count) }
        source.frameLength = AVAudioFrameCount(samples.count)
        let input = PendingInput(source)
        var error: NSError?
        // The end of the stream flushes the resampler, so the last few samples come out too.
        let status = converter.convert(to: converted, error: &error) { _, inputStatus in
            guard let buffer = input.take() else {
                inputStatus.pointee = .endOfStream
                return nil
            }
            inputStatus.pointee = .haveData
            return buffer
        }
        guard status != .error, let channel = converted.floatChannelData?[0] else { return [] }
        return Array(UnsafeBufferPointer(start: channel, count: Int(converted.frameLength)))
    }
}

extension SystemVoice: AVSpeechSynthesizerDelegate {
    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        ended(utterance)
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        ended(utterance)
    }
}

/// One utterance's audio as it arrives. It ends once, at whichever comes first: the empty
/// buffer that ends the audio, the delegate, the timeout, or a failure.
private final class Render: Sendable {
    private struct State: Sendable {
        var samples: [Float] = []
        var sampleRate = 0.0
        var continuation: CheckedContinuation<SynthesizedAudio, any Error>?
        var isFinished = false
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    func begin(_ continuation: CheckedContinuation<SynthesizedAudio, any Error>) {
        state.withLock { $0.continuation = continuation }
    }

    /// One buffer of the utterance's audio. The last one is empty.
    func receive(_ buffer: AVAudioBuffer) {
        guard let buffer = buffer as? AVAudioPCMBuffer else { return }
        guard buffer.frameLength > 0 else { return finish() }
        let samples = Self.monoSamples(of: buffer)
        let rate = buffer.format.sampleRate
        state.withLock { state in
            guard !state.isFinished else { return }
            state.samples += samples
            state.sampleRate = rate
        }
    }

    /// Ends the render with the audio so far, or with `error`.
    func finish(throwing error: (any Error)? = nil) {
        let ending = state.withLock { state -> (CheckedContinuation<SynthesizedAudio, any Error>, [Float], Double)? in
            guard !state.isFinished, let continuation = state.continuation else { return nil }
            state.isFinished = true
            state.continuation = nil
            return (continuation, state.samples, state.sampleRate)
        }
        guard let (continuation, samples, rate) = ending else { return }
        if let error {
            continuation.resume(throwing: error)
            return
        }
        let converted = SystemVoice.resampled(samples, from: rate)
        guard !converted.isEmpty else {
            continuation.resume(throwing: SystemVoiceError.noAudio)
            return
        }
        continuation.resume(returning: SynthesizedAudio(samples: converted, sampleRate: AudioEngine.playbackSampleRate))
    }

    /// Channel 0 of `buffer` as Float32, whatever its sample format.
    private static func monoSamples(of buffer: AVAudioPCMBuffer) -> [Float] {
        let count = Int(buffer.frameLength)
        let stride = buffer.stride
        if let channel = buffer.floatChannelData?[0] {
            return (0..<count).map { channel[$0 * stride] }
        }
        if let channel = buffer.int16ChannelData?[0] {
            return (0..<count).map { Float(channel[$0 * stride]) / 32_768 }
        }
        if let channel = buffer.int32ChannelData?[0] {
            return (0..<count).map { Float(channel[$0 * stride]) / 2_147_483_648 }
        }
        return []
    }
}
