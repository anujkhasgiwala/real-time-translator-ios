@preconcurrency import AVFoundation
import os
import TranslatorCore

/// A block of mic audio: 16 kHz mono PCM, and when the tap delivered it.
typealias MicBlock = (samples: [Int16], time: ContinuousClock.Instant)

enum AudioEngineError: LocalizedError {
    case noMicrophone
    case unsupportedFormat(String)

    var errorDescription: String? {
        switch self {
        case .noMicrophone: "There's no microphone to listen with."
        case .unsupportedFormat(let format): "The microphone's audio can't be converted (\(format))."
        }
    }
}

/// Capture and playback on one AVAudioEngine, so that voice processing's echo
/// cancellation hears what the phone says.
///
/// - **Mic:** voice processing on the input node (echo cancellation, noise suppression and
///   gain control), a tap of about 100 ms, and an AVAudioConverter to 16 kHz mono Int16.
///   The blocks come out of the stream `start()` returns, each with the time it arrived.
/// - **Speaker:** an AVAudioPlayerNode for Kokoro's 24 kHz mono Float32, into the main
///   mixer. A buffer's completion fires once it has been heard.
/// - **Levels** for the visualizer, written by taps and read on the main actor.
///
/// Make one per session. Everything runs on the main actor except the taps and the
/// completions, which AVAudioEngine calls on its own threads; they touch only what's
/// handed to them.
@MainActor
final class AudioEngine {
    /// The mic's rate after conversion: the rate PhraseSegmenter and the pipeline's
    /// `inputSampleRate` share.
    static let micSampleRate = 16_000
    /// Kokoro's rate.
    static let playbackSampleRate = 24_000

    /// Called when the system stops the engine, as a route or format change can.
    var onStopped: (() -> Void)?

    var micLevel: Double { micMeter.value }
    var playbackLevel: Double { playbackMeter.value }

    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let playbackFormat = AVAudioFormat(standardFormatWithSampleRate: Double(AudioEngine.playbackSampleRate), channels: 1)!
    private let micMeter = LevelMeter()
    private let playbackMeter = LevelMeter()
    private var micSink: AsyncStream<MicBlock>.Continuation?
    /// The format the mic tap converts from.
    private var tapFormat: AVAudioFormat?
    private var configurationObserver: (any NSObjectProtocol)?
    private var isStarted = false

    /// Starts capture and playback, and returns the mic's blocks. The stream ends on `stop()`.
    func start() throws -> AsyncStream<MicBlock> {
        precondition(!isStarted && micSink == nil, "an AudioEngine starts once")
        // Before the engine starts, and before the mic's format is read: voice processing
        // changes the format, and can give it more than one channel.
        try engine.inputNode.setVoiceProcessingEnabled(true)
        let (blocks, sink) = AsyncStream.makeStream(of: MicBlock.self, bufferingPolicy: .bufferingNewest(100))
        micSink = sink
        do {
            try installMicTap()
            engine.attach(player)
            engine.connect(player, to: engine.mainMixerNode, format: playbackFormat)
            // No format: the player's output is connected, so the tap takes the bus's own.
            player.installTap(onBus: 0, bufferSize: 2_400, format: nil, block: Self.levelTap(playbackMeter))
            engine.prepare()
            try engine.start()
        } catch {
            engine.inputNode.removeTap(onBus: 0)
            player.removeTap(onBus: 0)
            sink.finish()
            micSink = nil
            throw error
        }
        player.play()
        isStarted = true
        configurationObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.configurationChanged() }
        }
        return blocks
    }

    /// Queues one sentence for the speaker. `finished` runs on an audio thread once the
    /// sentence has been heard, or when playback stops, or at once if it can't be played.
    func play(_ audio: SynthesizedAudio, finished: @escaping @Sendable () -> Void) {
        guard isStarted, audio.sampleRate == Self.playbackSampleRate, !audio.samples.isEmpty,
              let buffer = AVAudioPCMBuffer(pcmFormat: playbackFormat, frameCapacity: AVAudioFrameCount(audio.samples.count)),
              let channel = buffer.floatChannelData?[0]
        else {
            finished()
            return
        }
        audio.samples.withUnsafeBufferPointer { samples in
            channel.update(from: samples.baseAddress!, count: samples.count)
        }
        buffer.frameLength = AVAudioFrameCount(audio.samples.count)
        // .dataPlayedBack: the completion fires once the audio has been heard, not when the
        // node has consumed it, so the mic stays closed until the phone is quiet.
        player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { @Sendable _ in
            finished()
        }
    }

    /// Pauses listening and speaking. Queued buffers wait, and play on `resume()`.
    func pause() {
        guard isStarted else { return }
        engine.pause()
        micMeter.value = 0
        playbackMeter.value = 0
    }

    /// Drops the buffers waiting to play, and the one playing. Their completions fire now,
    /// as the player stops, so whoever counts them stays in step. For when the system
    /// stopped the audio: what it does with a player's queue isn't documented.
    func dropQueuedSpeech() {
        guard isStarted else { return }
        player.stop()
        playbackMeter.value = 0
    }

    /// Restarts the engine after a pause, an interruption or a route change.
    func resume() throws {
        guard isStarted else { return }
        // A route change can stop the engine and change the mic's format, so the tap
        // follows the format.
        if engine.inputNode.outputFormat(forBus: 0) != tapFormat {
            engine.inputNode.removeTap(onBus: 0)
            try installMicTap()
        }
        if !engine.isRunning {
            engine.prepare()
            try engine.start()
        }
        player.play()
    }

    /// Stops everything and ends the mic's stream. The completions of buffers not yet
    /// heard fire now.
    func stop() {
        guard isStarted else { return }
        isStarted = false
        if let configurationObserver {
            NotificationCenter.default.removeObserver(configurationObserver)
        }
        configurationObserver = nil
        player.stop()
        engine.inputNode.removeTap(onBus: 0)
        player.removeTap(onBus: 0)
        engine.stop()
        micSink?.finish()
        micSink = nil
        micMeter.value = 0
        playbackMeter.value = 0
    }

    private func installMicTap() throws {
        guard let sink = micSink else { return }
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw AudioEngineError.noMicrophone }
        guard let converter = MicConverter(from: format, sampleRate: Self.micSampleRate) else {
            throw AudioEngineError.unsupportedFormat(format.description)
        }
        // About 100 ms a block. The system may deliver other sizes; PhraseCapture rechunks.
        input.installTap(
            onBus: 0,
            bufferSize: AVAudioFrameCount(format.sampleRate / 10),
            format: format,
            block: Self.micTap(converter: converter, sink: sink, meter: micMeter)
        )
        tapFormat = format
    }

    /// The system stopped the engine. The session restarts it unless it's paused.
    private func configurationChanged() {
        guard isStarted, !engine.isRunning else { return }
        dropQueuedSpeech()
        onStopped?()
    }

    // The taps are made outside the main actor: AVAudioEngine calls them on its own
    // thread, and a block made on the main actor would be isolated to it.

    private nonisolated static func micTap(
        converter: MicConverter,
        sink: AsyncStream<MicBlock>.Continuation,
        meter: LevelMeter
    ) -> AVAudioNodeTapBlock {
        { buffer, _ in
            let samples = converter.convert(buffer)
            guard !samples.isEmpty else { return }
            meter.value = PCM.rms(samples)
            sink.yield((samples: samples, time: .now))
        }
    }

    private nonisolated static func levelTap(_ meter: LevelMeter) -> AVAudioNodeTapBlock {
        { buffer, _ in
            guard let channel = buffer.floatChannelData?[0] else { return }
            meter.value = PCM.rms(UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))
        }
    }
}

/// A level written on an audio thread and read on the main actor.
final class LevelMeter: Sendable {
    private let state = OSAllocatedUnfairLock(initialState: 0.0)

    var value: Double {
        get { state.withLock { $0 } }
        set { state.withLock { $0 = newValue } }
    }
}

/// Converts the mic's buffers to mono Int16 at `sampleRate`. The converter keeps state
/// between calls, its resampler's history, so one converter serves the whole stream.
/// AVAudioConverter isn't Sendable: only the mic tap touches this, one call at a time.
final class MicConverter: @unchecked Sendable {
    private let converter: AVAudioConverter
    private let output: AVAudioFormat
    private let ratio: Double

    init?(from input: AVAudioFormat, sampleRate: Int) {
        guard let output = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: Double(sampleRate), channels: 1, interleaved: true),
              let converter = AVAudioConverter(from: input, to: output)
        else { return nil }
        // With voice processing the input can have more than one channel.
        converter.downmix = true
        self.converter = converter
        self.output = output
        ratio = Double(sampleRate) / input.sampleRate
    }

    /// What `buffer` converts to. The resampler holds a few samples back, which come out
    /// with the next buffer.
    func convert(_ buffer: AVAudioPCMBuffer) -> [Int16] {
        let capacity = AVAudioFrameCount((Double(buffer.frameLength) * ratio).rounded(.up)) + 64
        guard let converted = AVAudioPCMBuffer(pcmFormat: output, frameCapacity: capacity) else { return [] }
        let input = PendingInput(buffer)
        var error: NSError?
        let status = converter.convert(to: converted, error: &error) { _, inputStatus in
            guard let buffer = input.take() else {
                inputStatus.pointee = .noDataNow
                return nil
            }
            inputStatus.pointee = .haveData
            return buffer
        }
        guard status != .error, let channel = converted.int16ChannelData?[0] else { return [] }
        return Array(UnsafeBufferPointer(start: channel, count: Int(converted.frameLength)))
    }
}

/// The one buffer a conversion gets, handed over once. A box rather than a captured
/// `var`, since some SDKs make the converter's input block `@Sendable`.
private final class PendingInput: @unchecked Sendable {
    private var buffer: AVAudioPCMBuffer?

    init(_ buffer: AVAudioPCMBuffer) {
        self.buffer = buffer
    }

    func take() -> AVAudioPCMBuffer? {
        defer { buffer = nil }
        return buffer
    }
}
