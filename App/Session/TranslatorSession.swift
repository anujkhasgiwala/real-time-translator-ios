import Foundation
import Observation
import TranslatorCore

/// One session, from Start to Stop: the glue between the audio engine, the pipeline and
/// the Translator screen.
///
/// - **New each Start:** a session makes its own `TranslationPipeline` around the shared
///   engines, its own `PhraseCapture` and its own `TranscriptBoard`. A stopped pipeline
///   stays stopped, and phrase ids restart at 1.
/// - **One consumer** reads the pipeline's events for the whole session. It captures the
///   events, not the pipeline, so it doesn't keep the pipeline alive.
/// - **One submitter** forwards phrases from a stream, in order, and records when each was
///   submitted, by the id `submit` returns.
/// - **Half-duplex:** each speech buffer the player schedules can end the phrase being
///   captured, which is then submitted; each completion lets the mic open again 250 ms
///   after the last one.
/// - **One actor:** `PhraseCapture` has no locking, so the mic's blocks and the player's
///   completions both come to the main actor.
@MainActor @Observable
final class TranslatorSession {
    /// The pause after which a phrase goes to Gemma early, while the 400 ms that end it run
    /// out: Gemma gets a 200 ms head start, and the phrase is withdrawn if the speaker goes on.
    static let provisionalHangMs = 200
    /// Quiet audio kept from before each phrase starts, so a soft first syllable isn't clipped.
    static let preRollMs = 300
    /// At the 8 s cap, the phrase is cut at the quietest 100 ms in its last 1.5 s, not mid-word.
    static let quietCutMs = 1_500

    enum PauseReason: Equatable {
        /// The Pause button, or a tap on the visualizer.
        case user
        /// A call, Siri or an alarm took the audio.
        case interruption
        /// Headphones or another device came or went.
        case routeChange
    }

    enum Status: Equatable {
        case listening, translating, speaking, paused, micOff, stopped
    }

    let direction: Direction
    private(set) var board = TranscriptBoard()
    private(set) var isRunning = false
    private(set) var pauseReason: PauseReason?
    private(set) var isMicOn = true
    /// True from the first scheduled speech buffer until the last one has been heard.
    private(set) var isSpeaking = false
    /// The thermal state is serious or critical.
    private(set) var isHot = false
    /// Why the session ended, when it didn't end with the Stop button.
    private(set) var endMessage: String?
    /// Why the last resume failed.
    private(set) var resumeError: String?
    /// From each phrase's submit to its first `.speech` event, by phrase id. FixtureEval
    /// measures first audio the same way.
    private(set) var firstAudioSeconds: [Int: Double] = [:]

    /// Let go when the session stops, so an ended session left on screen doesn't keep the
    /// engines loaded.
    private var engines: Engines?
    /// How many earlier phrases go with each one as context; 0 for none.
    private let contextSize: Int
    /// Gemma writes the translation before the transcript.
    private let translatesFirst: Bool
    /// False for text only: nothing is spoken, so the mic is never held closed.
    let speaks: Bool
    /// Several people speak the source language.
    let groupConversation: Bool
    /// Names Gemma should spell as given.
    private var names: [String]
    /// Where the session is saved, phrase by phrase; nil when History is off.
    private let history: ConversationHistory?
    @ObservationIgnored private var record: ConversationRecord
    /// The last save, which the next one waits for, so the files are written in order.
    @ObservationIgnored private var saving: Task<Void, Never>?
    private let audio: AudioEngine
    private let audioSession = AudioSessionController()
    @ObservationIgnored private var capture: PhraseCapture
    @ObservationIgnored private var pipeline: TranslationPipeline?
    @ObservationIgnored private var phrases: AsyncStream<PhraseSegmenter.Event>.Continuation?
    @ObservationIgnored private var tasks: [Task<Void, Never>] = []
    @ObservationIgnored private var submittedAt: [Int: ContinuousClock.Instant] = [:]
    /// When each phrase's speaker went quiet, for the perf log's first audio.
    @ObservationIgnored private var speakerStoppedAt: [Int: ContinuousClock.Instant] = [:]
    @ObservationIgnored private var thermalObserver: (any NSObjectProtocol)?
    @ObservationIgnored private var isStarting = false
    @ObservationIgnored private var isResuming = false

    init(
        direction: Direction,
        engines: Engines,
        silenceThreshold: Double,
        contextSize: Int,
        translatesFirst: Bool,
        speaks: Bool = true,
        groupConversation: Bool = false,
        names: [String] = [],
        history: ConversationHistory? = nil
    ) {
        self.direction = direction
        self.engines = engines
        self.contextSize = contextSize
        self.translatesFirst = translatesFirst
        self.speaks = speaks
        self.groupConversation = groupConversation
        self.names = names
        self.history = history
        record = ConversationRecord(startedAt: .now, direction: direction, groupConversation: groupConversation)
        // A group's speakers stand at different distances: automatic gain would turn the
        // farther ones down.
        audio = AudioEngine(automaticGain: !groupConversation)
        // One sample rate for the segmenter and the pipeline: both describe the mic's audio.
        capture = PhraseCapture(segmenter: PhraseSegmenter.Configuration(
            sampleRate: AudioEngine.micSampleRate,
            silenceThreshold: silenceThreshold,
            provisionalHangMs: Self.provisionalHangMs,
            preRollMs: Self.preRollMs,
            quietCutMs: Self.quietCutMs
        ))
    }

    /// The status line.
    var status: Status {
        guard isRunning else { return .stopped }
        if pauseReason != nil { return .paused }
        if isSpeaking { return .speaking }
        if !board.translating.isEmpty { return .translating }
        return isMicOn ? .listening : .micOff
    }

    /// What the visualizer follows: the phone's voice while it speaks, else the mic. It's
    /// read on every frame and isn't observed.
    var level: Double {
        guard isRunning, pauseReason == nil else { return 0 }
        if isSpeaking { return audio.playbackLevel }
        return isMicOn ? audio.micLevel : 0
    }

    /// Starts listening. When the audio can't start, it throws and leaves nothing running.
    /// The audio's setup takes a moment, off the main thread.
    func start() async throws {
        guard !isRunning, !isStarting, pipeline == nil, let engines else { return }
        isStarting = true
        defer { isStarting = false }
        try await audioSession.activate()
        let blocks: AsyncStream<MicBlock>
        do {
            blocks = try await audio.start()
        } catch {
            audioSession.deactivate()
            throw error
        }
        var configuration = TranslationPipeline.Configuration(direction: direction)
        configuration.inputSampleRate = AudioEngine.micSampleRate
        configuration.contextSize = contextSize
        configuration.speaks = speaks
        configuration.prompts = PromptBuilder(
            preserveNumbers: true,
            avoidsSlang: true,
            contextStyle: .separated,
            translationFirst: translatesFirst,
            groupConversation: groupConversation
        )
        // The NAMES directive comes only with a list: on the Mac the directive alone helped
        // little, and turned an English "Anuj" into "Manoj" in 8 of 10 runs; with the list,
        // names were right in 86% of runs instead of 76% (transcript) and 68% (translation).
        .withNames(names)
        let pipeline = TranslationPipeline(model: engines.model, voice: engines.voice, configuration: configuration)
        self.pipeline = pipeline
        let (phraseStream, phraseSink) = AsyncStream.makeStream(of: PhraseSegmenter.Event.self)
        phrases = phraseSink
        isRunning = true
        audioSession.onEvent = { [weak self] event in self?.audioSessionEvent(event) }
        audio.onStopped = { [weak self] in self?.engineStopped() }

        let events = pipeline.events
        tasks = [
            // The one consumer of the pipeline's events.
            Task { [weak self] in
                for await event in events {
                    self?.handle(event)
                }
                self?.board.end()
            },
            // The one submitter. The commit or withdrawal of a phrase sent early follows it in
            // the stream, so this keeps them in order.
            Task { [weak self] in
                var offered: Int?
                for await event in phraseStream {
                    let now = ContinuousClock.now
                    switch event {
                    case .phrase(let samples):
                        guard let id = await pipeline.submit(samples) else { return }
                        self?.submitted(id, samples: samples.count, at: now, early: false)
                    case .provisional(let samples):
                        guard let id = await pipeline.submitProvisional(samples) else { return }
                        offered = id
                        self?.submitted(id, samples: samples.count, at: now, early: true)
                    case .commit:
                        guard let id = offered else { continue }
                        offered = nil
                        await pipeline.commit(id)
                    case .withdraw:
                        guard let id = offered else { continue }
                        offered = nil
                        await pipeline.withdraw(id)
                        PerfLog.note("phrase \(id): withdrawn, the speaker went on")
                    }
                }
            },
            // The mic.
            Task { [weak self] in
                for await block in blocks {
                    self?.heard(block.samples, at: block.time)
                }
            },
        ]
        observeThermalState()
        ScreenAwake.hold(.session)
    }

    /// Ends the session: the pipeline, the audio and the tasks. Safe to call more than once.
    func stop(endMessage: String? = nil) async {
        guard isRunning else { return }
        isRunning = false
        self.endMessage = endMessage
        pauseReason = nil
        isSpeaking = false
        phrases?.finish()
        phrases = nil
        // Dropping a Task doesn't cancel it.
        for task in tasks {
            task.cancel()
        }
        tasks = []
        board.end()
        audio.stop()
        audioSession.deactivate()
        if let thermalObserver {
            NotificationCenter.default.removeObserver(thermalObserver)
        }
        thermalObserver = nil
        ScreenAwake.release(.session)
        await pipeline?.stop()
        pipeline = nil
        engines = nil
    }

    /// Pauses listening and speaking. Events keep coming, and their speech queues up and
    /// plays on resume; the pipeline has no pause of its own.
    func pause(_ reason: PauseReason = .user) {
        guard isRunning else { return }
        if pauseReason == nil {
            audio.pause()
            // Audio from before the pause never joins audio from after it.
            if let event = capture.discardPhrase() {
                phrases?.yield(event)
            }
            pauseReason = reason
        } else if reason != .user {
            // Paused already, and now the system has the audio too: "tap to resume".
            pauseReason = reason
        }
        if reason != .user {
            // The system has stopped the audio, during a pause or not. The sentence it cut
            // off is dropped, and its completion fires, so the mic doesn't wait for it
            // forever. Speech that comes during the pause still queues and plays on resume.
            audio.dropQueuedSpeech()
        }
        resumeError = nil
    }

    func resume() async {
        guard isRunning, pauseReason != nil, !isResuming else { return }
        isResuming = true
        defer { isResuming = false }
        do {
            try await audioSession.activate()
            // Stopped while the audio session came back.
            guard isRunning, pauseReason != nil else { return }
            try audio.resume()
            pauseReason = nil
            resumeError = nil
        } catch {
            resumeError = describe(error)
        }
    }

    func togglePause() {
        if pauseReason == nil {
            pause()
        } else {
            Task { await resume() }
        }
    }

    /// Mic off stops feeding the capture and drops the phrase half captured.
    func toggleMic() {
        guard isRunning else { return }
        isMicOn.toggle()
        if !isMicOn, let event = capture.discardPhrase() {
            phrases?.yield(event)
        }
    }

    /// Notes a phrase handed to the pipeline. One sent early went `provisionalHangMs` after its
    /// speaker stopped; any other was cut by the phone speaking or by the length cap, about when
    /// the speaker stopped.
    private func submitted(_ id: Int, samples: Int, at time: ContinuousClock.Instant, early: Bool) {
        submittedAt[id] = time
        speakerStoppedAt[id] = early ? time - .milliseconds(Self.provisionalHangMs) : time
        PerfLog.note("phrase \(id): \(Format.seconds(Double(samples) / Double(AudioEngine.micSampleRate))) of audio"
            + (early ? ", sent early" : ""))
    }

    private func heard(_ samples: [Int16], at time: ContinuousClock.Instant) {
        guard isRunning, pauseReason == nil, isMicOn else { return }
        for event in capture.process(samples, at: time) {
            phrases?.yield(event)
        }
    }

    private func handle(_ event: PipelineEvent) {
        // Events produced before stop() can arrive after it.
        guard isRunning else { return }
        if case .speech(let chunk) = event {
            speak(chunk)
        }
        if case .transcript(let entry) = event {
            remember(entry)
            PerfLog.note("phrase \(entry.phraseID): first text \(entry.firstTokenSeconds.map(Format.seconds) ?? "-"), "
                + "all text \(Format.seconds(entry.modelSeconds)), \(entry.source.count) + \(entry.target.count) characters")
        }
        board.apply(event)
        if case .fatal(let message) = event {
            Task { await stop(endMessage: message) }
        }
    }

    /// Changes the names Gemma spells as given, from the next phrase.
    func setNames(_ names: [String]) {
        guard names != self.names else { return }
        self.names = names
        PerfLog.note("names changed: \(names.count)")
        Task { await pipeline?.setNames(names) }
    }

    /// Adds the phrase to the session's History record and saves it.
    private func remember(_ entry: TranscriptEntry) {
        guard let history else { return }
        record.append(.init(source: entry.source, target: entry.target, at: .now))
        let snapshot = record
        let previous = saving
        saving = Task {
            await previous?.value
            do {
                try await history.save(snapshot)
            } catch {
                PerfLog.note("couldn't save History: \(describe(error))")
            }
        }
    }

    private func speak(_ chunk: SpeechChunk) {
        if firstAudioSeconds[chunk.phraseID] == nil, let submitted = submittedAt[chunk.phraseID] {
            let seconds = submitted.duration(to: .now).asSeconds
            firstAudioSeconds[chunk.phraseID] = seconds
            let afterStop = speakerStoppedAt[chunk.phraseID].map { Format.seconds($0.duration(to: .now).asSeconds) } ?? "-"
            PerfLog.note("phrase \(chunk.phraseID): first audio \(Format.seconds(seconds)), \(afterStop) after the speaker stopped, "
                + "voice \(Format.seconds(chunk.synthesisSeconds))")
        }
        // When this buffer starts the phone speaking, the phrase being captured ends here.
        if let event = capture.speechBufferScheduled() {
            phrases?.yield(event)
        }
        isSpeaking = capture.isSpeaking
        audio.play(chunk.audio) { [weak self] in
            let session = self
            Task { @MainActor in session?.speechBufferFinished() }
        }
    }

    private func speechBufferFinished() {
        guard isRunning else { return }
        capture.speechBufferFinished(at: .now)
        isSpeaking = capture.isSpeaking
    }

    private func audioSessionEvent(_ event: AudioSessionController.Event) {
        switch event {
        case .interrupted:
            pause(.interruption)
        case .routeChanged:
            pause(.routeChange)
        case .mediaServicesReset:
            Task { await stop(endMessage: "The iPhone's audio restarted, so the session ended.") }
        }
    }

    /// The system stopped the engine, as a format change can. Unless the session is
    /// paused, start it again, and pause if that fails.
    private func engineStopped() {
        guard isRunning, pauseReason == nil else { return }
        do {
            try audio.resume()
        } catch {
            pause(.routeChange)
        }
    }

    private func observeThermalState() {
        updateThermalState()
        // Posted on any thread; handed to the main actor without making the poster wait.
        thermalObserver = NotificationCenter.default.addObserver(
            forName: ProcessInfo.thermalStateDidChangeNotification, object: nil, queue: nil
        ) { [weak self] _ in
            let session = self
            Task { @MainActor in session?.updateThermalState() }
        }
    }

    private func updateThermalState() {
        let state = ProcessInfo.processInfo.thermalState
        PerfLog.note("thermal state \(Self.name(of: state))")
        isHot = state == .serious || state == .critical
    }

    private static func name(of state: ProcessInfo.ThermalState) -> String {
        switch state {
        case .nominal: "nominal"
        case .fair: "fair"
        case .serious: "serious"
        case .critical: "critical"
        @unknown default: "unknown"
        }
    }
}
