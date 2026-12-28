@preconcurrency import AVFoundation
import os
import TranslatorCore

/// A block of mic audio: 16 kHz mono PCM, and when the tap delivered it.
typealias MicBlock = (samples: [Int16], time: ContinuousClock.Instant)

enum AudioEngineError: LocalizedError {
    case noMicrophone

    var errorDescription: String? {
        "There's no microphone to listen with."
    }
}

/// Capture and playback on one AVAudioEngine, so that voice processing's echo
/// cancellation hears what the phone says.
///
/// - **Mic:** voice processing on the input node (echo cancellation, noise suppression and
///   gain control), a tap of about 100 ms, and an AVAudioConverter to 16 kHz mono Int16.
///   The blocks come out of the stream `start()` returns, each with the time it arrived.
/// - **Speaker:** an AVAudioPlayerNode for Supertonic's 44.1 kHz mono Float32, into the
///   main mixer. A buffer's completion fires once it has been heard.
/// - **Levels** for the visualizer, written by taps and read on the main actor.
///
/// Make one per session. Everything runs on the main actor except the taps and the
/// completions, which AVAudioEngine calls on its own threads and which touch only what's
/// handed to them, and the setup and teardown, which block for hundreds of milliseconds
/// and run on `AudioControl`'s queue.
@MainActor
final class AudioEngine {
    /// The mic's rate after conversion: the rate PhraseSegmenter and the pipeline's
    /// `inputSampleRate` share.
    nonisolated static let micSampleRate = 16_000
    /// Supertonic's rate.
    nonisolated static let playbackSampleRate = 44_100

    /// Called when the system stops the engine, as a route or format change can.
    var onStopped: (() -> Void)?

    var micLevel: Double { micMeter.value }
    var playbackLevel: Double { playbackMeter.value }

    private let nodes = Nodes()
    private var engine: AVAudioEngine { nodes.engine }
    private var player: AVAudioPlayerNode { nodes.player }
    private let playbackFormat = AVAudioFormat(standardFormatWithSampleRate: Double(AudioEngine.playbackSampleRate), channels: 1)!
    private let micMeter = LevelMeter()
    private let playbackMeter = LevelMeter()
    private var micSink: AsyncStream<MicBlock>.Continuation?
    private var configurationObserver: (any NSObjectProtocol)?
    private var isStarted = false
    /// Voice processing's automatic gain control. Off for a group, where it turns down
    /// speakers farther from the phone; echo cancellation and noise suppression stay on.
    private let automaticGain: Bool

    init(automaticGain: Bool = true) {
        self.automaticGain = automaticGain
    }

    /// Starts capture and playback, and returns the mic's blocks. The stream ends on `stop()`.
    /// The setup runs on `AudioControl`'s queue, voice processing taking most of its time;
    /// nothing on the main actor touches the engine until it's done.
    func start() async throws -> AsyncStream<MicBlock> {
        precondition(!isStarted && micSink == nil, "an AudioEngine starts once")
        let (blocks, sink) = AsyncStream.makeStream(of: MicBlock.self, bufferingPolicy: .bufferingNewest(100))
        micSink = sink
        let nodes = nodes
        let playbackFormat = playbackFormat
        let micMeter = micMeter
        let playbackMeter = playbackMeter
        let automaticGain = automaticGain
        do {
            try await AudioControl.run {
                let engine = nodes.engine
                let player = nodes.player
                // Before the engine starts, and before the mic's format is read: voice
                // processing changes the format, and can give it more than one channel.
                try engine.inputNode.setVoiceProcessingEnabled(true)
                engine.inputNode.isVoiceProcessingAGCEnabled = automaticGain
                do {
                    try Self.installMicTap(on: engine, sink: sink, meter: micMeter)
                    engine.attach(player)
                    engine.connect(player, to: engine.mainMixerNode, format: playbackFormat)
                    // No format: the player's output is connected, so the tap takes the bus's own.
                    player.installTap(onBus: 0, bufferSize: 2_400, format: nil, block: Self.levelTap(playbackMeter))
                    engine.prepare()
                    try engine.start()
                } catch {
                    engine.inputNode.removeTap(onBus: 0)
                    if player.engine != nil {
                        player.removeTap(onBus: 0)
                    }
                    throw error
                }
            }
        } catch {
            sink.finish()
            micSink = nil
            throw error
        }
        isStarted = true
        if engine.isRunning {
            player.play()
        }
        // The engine posts this on its own queue and waits for the observers, so the work
        // hops to the main actor instead of running there while that queue is blocked.
        configurationObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil
        ) { [weak self] _ in
            let owner = self
            Task { @MainActor in owner?.configurationChanged() }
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
        if !engine.isRunning {
            // A route change can change the hardware's format, and the input chain has to
            // follow it, so the tap goes back on with the bus's current format.
            engine.inputNode.removeTap(onBus: 0)
            try installMicTap()
            engine.prepare()
            try engine.start()
        }
        player.play()
    }

    /// Stops everything and ends the mic's stream. The teardown blocks, so it's queued on
    /// `AudioControl`'s queue without waiting; the completions of buffers not yet heard
    /// fire there, as the player stops.
    func stop() {
        guard isStarted else { return }
        isStarted = false
        if let configurationObserver {
            NotificationCenter.default.removeObserver(configurationObserver)
        }
        configurationObserver = nil
        micSink?.finish()
        micSink = nil
        micMeter.value = 0
        playbackMeter.value = 0
        let nodes = nodes
        AudioControl.queue.async {
            nodes.player.stop()
            nodes.engine.inputNode.removeTap(onBus: 0)
            nodes.player.removeTap(onBus: 0)
            nodes.engine.stop()
        }
    }

    private func installMicTap() throws {
        guard let sink = micSink else { return }
        try Self.installMicTap(on: engine, sink: sink, meter: micMeter)
    }

    private nonisolated static func installMicTap(
        on engine: AVAudioEngine,
        sink: AsyncStream<MicBlock>.Continuation,
        meter: LevelMeter
    ) throws {
        let input = engine.inputNode
        let hardware = input.inputFormat(forBus: 0)
        guard hardware.sampleRate > 0, hardware.channelCount > 0 else { throw AudioEngineError.noMicrophone }
        // No format: a format given here would stay pinned to the bus after a route change.
        // The converter follows whatever format the buffers come in. About 100 ms a block;
        // the system may deliver other sizes, and PhraseCapture rechunks.
        input.installTap(
            onBus: 0,
            bufferSize: AVAudioFrameCount(hardware.sampleRate / 10),
            format: nil,
            block: micTap(converter: MicConverter(sampleRate: micSampleRate), sink: sink, meter: meter)
        )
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

/// The engine and its player. `AudioControl`'s queue sets them up and tears them down,
/// and the main actor never uses them at the same time: it waits for the setup, and
/// touches nothing once the teardown is queued.
private final class Nodes: @unchecked Sendable {
    let engine = AVAudioEngine()
    let player = AVAudioPlayerNode()
}

/// The one serial queue for the audio calls that block: activating and deactivating the
/// session, and starting and stopping the engine. They take hundreds of milliseconds, too
/// long for the main thread, and one queue keeps them in order.
enum AudioControl {
    static let queue = DispatchQueue(label: "AudioControl", qos: .userInitiated)

    /// Runs `work` on the queue and waits for it.
    static func run<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                continuation.resume(with: Result { try work() })
            }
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
/// between calls, its resampler's history, so it serves the whole stream, and it's made
/// again only when the buffers' format changes. AVAudioConverter isn't Sendable: only the
/// mic tap touches this, one call at a time.
final class MicConverter: @unchecked Sendable {
    private let output: AVAudioFormat
    private var converter: AVAudioConverter?
    private var input: AVAudioFormat?

    init(sampleRate: Int) {
        output = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: Double(sampleRate), channels: 1, interleaved: true)!
    }

    /// What `buffer` converts to. The resampler holds a few samples back, which come out
    /// with the next buffer.
    func convert(_ buffer: AVAudioPCMBuffer) -> [Int16] {
        guard let converter = converter(for: buffer.format) else { return [] }
        let ratio = output.sampleRate / buffer.format.sampleRate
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

    private func converter(for format: AVAudioFormat) -> AVAudioConverter? {
        if let converter, format == input {
            return converter
        }
        input = format
        converter = AVAudioConverter(from: format, to: output)
        // With voice processing the input can have more than one channel.
        converter?.downmix = true
        return converter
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
