import Foundation
import GemmaEngine
import KokoroEngine
import ModelStore
import Observation
import os
import SwiftUI
import TranslatorCore

/// The app's state: the one `ModelStore`, the downloads, the engines, and the settings
/// that outlive a launch.
@MainActor @Observable
final class AppModel {
    /// What the app downloads, in order. The voice goes first: it's small, so a broken
    /// connection shows up early.
    static let packs = [ModelCatalog.kokoro, ModelCatalog.gemmaE2B]
    static let gemmaPack = ModelCatalog.gemmaE2B
    static var downloadSize: Int64 { packs.reduce(0) { $0 + $1.totalSize } }

    /// The phrase detector's loudness threshold: the slider's range, and where it starts.
    static let thresholdRange = 0.002...0.05
    static let defaultThreshold = 0.01

    enum Setup: Equatable {
        case checking
        /// Some files are missing.
        case needed
        case downloading(DownloadStep)
        /// The download stopped: the Stop button, or a delete. Partial files are kept.
        case stopped
        case failed(String)
        case ready
    }

    struct DownloadStep: Equatable {
        /// Bytes on disk across all the packs, partial files included, and their total.
        var done: Int64
        var total: Int64
        /// The file being hashed, when that's the step. It takes a while for gigabytes.
        var verifying: String?
    }

    /// The engines, once every file is ready.
    enum Loading: Equatable {
        case idle
        /// `isFirstLoad`: LiteRT-LM has no GPU cache for this iPhone yet, so the load takes
        /// about 2 minutes instead of seconds.
        case loading(since: Date, isFirstLoad: Bool)
        case failed(String)
        case loaded
    }

    /// What a pack's folder holds, for Settings.
    struct StorageItem: Identifiable, Sendable {
        let id: String
        let name: String
        let bytes: Int64
    }

    /// Application Support/Models, one folder per pack.
    let store = ModelStore(directory: URL.applicationSupportDirectory.appending(path: "Models", directoryHint: .isDirectory))
    private(set) var setup = Setup.checking
    /// The ids of the packs that are downloaded and verified.
    private(set) var readyPacks: Set<String> = []
    private(set) var loading = Loading.idle
    private(set) var engines: Engines?
    /// The running session, or the one that ended and is still on screen.
    private(set) var session: TranslatorSession?
    /// Why Start failed, for an alert.
    var startError: String?
    let diagnostics = DiagnosticsRunner()
    /// Diagnostics over everything, for a launch with -runDiagnostics.
    var showsLaunchDiagnostics = false

    /// `-runDiagnostics` runs Diagnostics once the engines have loaded, so it can be run
    /// with `xcrun devicectl device process launch … -- -runDiagnostics`.
    static let runsDiagnosticsAtLaunch = ProcessInfo.processInfo.arguments.contains("-runDiagnostics")

    /// The last direction, kept across launches.
    var direction: Direction {
        get { storedDirection }
        set {
            storedDirection = newValue
            UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: Keys.direction)
        }
    }

    /// The source language. Picking the target's language swaps the two, so they never match.
    var sourceLanguage: Language {
        get { direction.source }
        set { direction = newValue == direction.target ? direction.reversed : Direction(source: newValue, target: direction.target) }
    }

    /// The target language. Picking the source's language swaps the two.
    var targetLanguage: Language {
        get { direction.target }
        set { direction = newValue == direction.source ? direction.reversed : Direction(source: direction.source, target: newValue) }
    }

    var showsStartError: Bool {
        get { startError != nil }
        set { if !newValue { startError = nil } }
    }

    /// The loudness threshold, kept across launches and clamped to `thresholdRange`.
    var micThreshold: Double {
        get { storedThreshold }
        set {
            storedThreshold = min(max(newValue, Self.thresholdRange.lowerBound), Self.thresholdRange.upperBound)
            UserDefaults.standard.set(storedThreshold, forKey: Keys.threshold)
        }
    }

    /// Whether each phrase goes to Gemma with the session's last 10 phrases as context, as
    /// the svc does. On by default: the pipeline's prompt marks them as reference only, so
    /// E2B no longer repeats them in its answer. Kept across launches.
    var usesContext: Bool {
        get { storedUsesContext }
        set {
            storedUsesContext = newValue
            UserDefaults.standard.set(newValue, forKey: Keys.usesContext)
        }
    }

    /// The Translator screen's colors, the web app's three themes. Kept across launches.
    var theme: SoundscapeTheme {
        get { storedTheme }
        set {
            storedTheme = newValue
            UserDefaults.standard.set(newValue.rawValue, forKey: Keys.theme)
        }
    }

    /// Experimental: LiteRT-LM's speculative decoding for Gemma. Off by default. Kept across
    /// launches, and applies from the next phrase.
    var usesSpeculativeDecoding: Bool {
        get { storedSpeculativeDecoding }
        set {
            storedSpeculativeDecoding = newValue
            UserDefaults.standard.set(newValue, forKey: Keys.speculativeDecoding)
            if let engines {
                engines.model.usesSpeculativeDecoding = newValue
            }
        }
    }

    /// The Preparing screen is for the first load, which takes minutes, and for a failed
    /// one. Every other load takes seconds and happens behind Start.
    var showsPreparing: Bool {
        switch loading {
        case .loading(_, let isFirstLoad): isFirstLoad
        case .failed: true
        case .idle, .loaded: false
        }
    }

    private var storedDirection: Direction
    private var storedThreshold: Double
    private var storedUsesContext: Bool
    private var storedTheme: SoundscapeTheme
    private var storedSpeculativeDecoding: Bool
    @ObservationIgnored private var didLaunch = false
    @ObservationIgnored private var didRunLaunchDiagnostics = false
    @ObservationIgnored private var downloadTask: Task<Void, Never>?
    /// Made from a verified pack, and kept until Translator goes to the background or the
    /// pack is deleted. espeak-ng starts only once per process, and stays for later voices.
    @ObservationIgnored private var voice: (voice: SherpaKokoroVoice, seconds: Double)?
    @ObservationIgnored private var isInBackground = false
    /// Translator is on screen and can take input: not behind Control Center, a call or the
    /// app switcher.
    @ObservationIgnored private var isSceneActive = true
    @ObservationIgnored private var isStartingSession = false
    /// A session stopping because Translator left the screen. The engines are freed after it.
    @ObservationIgnored private var sessionStop: Task<Void, Never>?
    /// The last unload, which a load waits for.
    @ObservationIgnored private var unload: Task<Void, Never>?
    #if os(iOS)
    @ObservationIgnored private let stallWatch = StallWatch()
    #endif

    private enum Keys {
        static let direction = "direction"
        static let threshold = "micThreshold"
        static let usesContext = "usesContext"
        static let theme = "theme"
        static let speculativeDecoding = "speculativeDecoding"
    }

    init() {
        let saved = UserDefaults.standard.data(forKey: Keys.direction).flatMap { try? JSONDecoder().decode(Direction.self, from: $0) }
        storedDirection = saved.flatMap { $0.source == $0.target ? nil : $0 } ?? Direction(source: .english, target: .spanish)
        let threshold = UserDefaults.standard.object(forKey: Keys.threshold) as? Double ?? Self.defaultThreshold
        storedThreshold = min(max(threshold, Self.thresholdRange.lowerBound), Self.thresholdRange.upperBound)
        storedUsesContext = UserDefaults.standard.object(forKey: Keys.usesContext) as? Bool ?? true
        storedTheme = UserDefaults.standard.string(forKey: Keys.theme).flatMap(SoundscapeTheme.init(rawValue:)) ?? .neon
        storedSpeculativeDecoding = UserDefaults.standard.bool(forKey: Keys.speculativeDecoding)
    }

    // MARK: Files

    /// Checks the files, then loads the engines if they're all there.
    func launch() async {
        guard !didLaunch else { return }
        didLaunch = true
        #if os(iOS)
        stallWatch.context = { [weak self] in self?.activity ?? "" }
        stallWatch.start()
        #endif
        await checkFiles()
        if setup == .ready {
            await loadEngines()
        }
    }

    private func checkFiles() async {
        var ready: Set<String> = []
        for pack in Self.packs {
            if await store.isReady(pack) {
                ready.insert(pack.id)
            }
        }
        readyPacks = ready
        setup = ready.count == Self.packs.count ? .ready : .needed
    }

    /// Downloads whatever is missing, resuming partial files, then loads the engines.
    func download() {
        guard downloadTask == nil else { return }
        switch setup {
        case .needed, .stopped, .failed: break
        case .checking, .downloading, .ready: return
        }
        downloadTask = Task {
            await runDownloads()
            downloadTask = nil
            if setup == .ready {
                await loadEngines()
            }
        }
    }

    /// Stops the download. It resumes from the partial files later.
    func stopDownload() {
        downloadTask?.cancel()
    }

    private func runDownloads() async {
        let total = Self.downloadSize
        setup = .downloading(DownloadStep(done: 0, total: total))
        ScreenAwake.hold(.download)
        defer { ScreenAwake.release(.download) }
        do {
            var finished: Int64 = 0
            for pack in Self.packs {
                try await download(pack, after: finished, of: total)
                finished += pack.totalSize
                readyPacks.insert(pack.id)
            }
            setup = .ready
        } catch is CancellationError {
            setup = .stopped
        } catch {
            setup = .failed(describe(error))
        }
    }

    /// Downloads one pack. `finished` is what the packs before it count for.
    private func download(_ pack: ModelPack, after finished: Int64, of total: Int64) async throws {
        // The store reports on a background thread, one report at a time, and waits for
        // each, so the reports are handed to the main actor through a stream, in order.
        let (reports, sink) = AsyncStream.makeStream(of: DownloadProgress.self)
        let shown = Task {
            for await report in reports {
                show(report, after: finished, of: total)
            }
        }
        defer { sink.finish() }
        try await store.download(pack) { sink.yield($0) }
        sink.finish()
        await shown.value
    }

    private func show(_ report: DownloadProgress, after finished: Int64, of total: Int64) {
        guard case .downloading(let step) = setup else { return }
        switch report {
        case .downloading(let done, _):
            setup = .downloading(DownloadStep(done: finished + done, total: total))
        case .verifying(let file):
            setup = .downloading(DownloadStep(done: step.done, total: total, verifying: file))
        }
    }

    // MARK: Engines

    /// Loads the voice and Gemma side by side. A failure shows on the Preparing screen, with
    /// Retry.
    func loadEngines() async {
        guard setup == .ready, engines == nil, !isInBackground else { return }
        if case .loading = loading { return }
        let cacheDirectory = store.folder(for: Self.gemmaPack).appending(path: "litert-cache", directoryHint: .isDirectory)
        loading = .loading(since: .now, isFirstLoad: Self.isEmptyFolder(cacheDirectory))
        ScreenAwake.hold(.loading)
        defer { ScreenAwake.release(.loading) }
        // Two copies at once would take twice the memory, so the last unload finishes first.
        await unload?.value
        do {
            // sherpa-onnx ends the process on some corrupt files instead of throwing, so the
            // voice is made only from a verified pack. An unchecked one would crash every
            // launch, before Setup could repair the files.
            guard await store.isReady(ModelCatalog.kokoro), await store.isReady(Self.gemmaPack) else {
                loading = .idle
                await checkFiles()
                return
            }
            guard let file = Self.gemmaPack.files.first else { throw AppError.missingResource(Self.gemmaPack.id) }
            let modelURL = store.location(of: file, in: Self.gemmaPack)
            // The voice is CPU work, so it overlaps Gemma's file reads and GPU setup.
            async let voiceLoad = loadedVoice()
            async let modelLoad = Engines.loadModel(modelURL, cacheDirectory: cacheDirectory)
            let (voice, model) = try await (voiceLoad, modelLoad)
            model.model.usesSpeculativeDecoding = usesSpeculativeDecoding
            engines = Engines(
                model: model.model,
                voice: voice.voice,
                systemVoice: SystemVoice(),
                modelName: file.name,
                modelLoadSeconds: model.seconds,
                voiceLoadSeconds: voice.seconds
            )
            loading = .loaded
            PerfLog.noteMemory("engines loaded: Gemma \(Format.seconds(model.seconds)), voice \(Format.seconds(voice.seconds))")
        } catch {
            // The GPU is off limits in the background, so a load that failed there is tried
            // again when Translator is back on screen.
            loading = isInBackground ? .idle : .failed(describe(error))
            PerfLog.note("engines failed to load: \(describe(error))")
            if isInBackground {
                unloadEngines()  // the voice, if it loaded
            }
            return
        }
        if isInBackground {
            // Translator left the screen during the load.
            unloadEngines()
            return
        }
        if Self.runsDiagnosticsAtLaunch, !didRunLaunchDiagnostics {
            didRunLaunchDiagnostics = true
            showsLaunchDiagnostics = true
            runDiagnostics()
        }
    }

    func retryLoading() {
        guard case .failed = loading else { return }
        loading = .idle
        Task { await loadEngines() }
    }

    /// Frees Gemma and the voice: they hold about 2 GB, and an app that size slows the rest
    /// of the phone even while it's suspended. A session that's stopping still holds them,
    /// so they go once it has stopped. The last reference goes on a background thread,
    /// since LiteRT-LM's teardown takes a moment, with time asked of iOS to finish.
    private func unloadEngines() {
        guard engines != nil || voice != nil else { return }
        let models = (engines, voice)
        engines = nil
        voice = nil
        // A load still running sets its own state when it ends.
        if case .loaded = loading {
            loading = .idle
        }
        let stopping = sessionStop
        // Taken out in the task, so they're let go there, not wherever the task ends up freed.
        let held = OSAllocatedUnfairLock(initialState: Optional(models))
        let freeing = Task.detached(priority: .utility) {
            await stopping?.value
            let taken = held.withLock { models in
                defer { models = nil }
                return models
            }
            withExtendedLifetime(taken) {}
        }
        #if os(iOS)
        let time = BackgroundTime("Free the models")
        #endif
        unload = Task {
            await freeing.value
            PerfLog.noteMemory("engines freed")
            #if os(iOS)
            time.end()
            #endif
        }
    }

    /// Whether `folder` is missing or empty, as LiteRT-LM's cache is before the first load.
    private nonisolated static func isEmptyFolder(_ folder: URL) -> Bool {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).isEmpty
    }

    /// The voice, made the first time it's needed.
    private func loadedVoice() async throws -> (voice: SherpaKokoroVoice, seconds: Double) {
        if let voice { return voice }
        guard let espeakData = Bundle.main.url(forResource: "espeak-ng-data", withExtension: nil) else {
            throw AppError.missingResource("espeak-ng-data")
        }
        let made = try await Engines.makeVoice(kokoroDirectory: store.folder(for: ModelCatalog.kokoro), espeakData: espeakData)
        voice = made
        return made
    }

    // MARK: Sessions

    /// Starts a session in the current direction, with a new pipeline around the loaded
    /// engines. The caller has the mic permission. The audio takes a moment to start; if
    /// Translator leaves the screen meanwhile, the session stops again.
    func startSession() async {
        guard let engines, session == nil, !isStartingSession, !diagnostics.isRunning else { return }
        isStartingSession = true
        defer { isStartingSession = false }
        let session = TranslatorSession(
            direction: direction,
            engines: engines,
            silenceThreshold: micThreshold,
            contextSize: usesContext ? ConversationContext.defaultMaxPhrases : 0
        )
        do {
            try await session.start()
        } catch {
            startError = describe(error)
            return
        }
        guard isSceneActive else {
            await session.stop()
            return
        }
        self.session = session
        PerfLog.noteMemory("session started, context \(usesContext ? "on" : "off"), speculative decoding \(usesSpeculativeDecoding ? "on" : "off")")
    }

    /// The Stop button, or Done once a session ended on its own: back to Start.
    func closeSession() async {
        guard let session else { return }
        await session.stop()
        self.session = nil
    }

    /// iOS allows no GPU work in the background, so a session, or a Diagnostics run, ends
    /// when the scene stops being active. In the background the engines are freed too, and
    /// they load again when Translator is back on screen.
    func sceneChanged(to phase: ScenePhase) {
        isSceneActive = phase == .active
        switch phase {
        case .active:
            isInBackground = false
            #if os(iOS)
            stallWatch.start()
            #endif
            Task { await loadEngines() }
        case .inactive:
            stopWork()
        case .background:
            isInBackground = true
            #if os(iOS)
            stallWatch.stop()
            #endif
            stopWork()
            unloadEngines()
        @unknown default:
            break
        }
    }

    private func stopWork() {
        if let session, session.isRunning, sessionStop == nil {
            sessionStop = Task {
                await session.stop(endMessage: "The session ended when Translator left the screen.")
                sessionStop = nil
            }
        }
        diagnostics.stop()
    }

    /// What the app is doing, for the stall notes.
    private var activity: String {
        if case .loading = loading { return "while loading the models" }
        if let session, session.isRunning { return "during a session, \(session.status)" }
        return ""
    }

    /// Runs Diagnostics with the loaded engines. Never during a session.
    func runDiagnostics() {
        guard let engines, session == nil else { return }
        diagnostics.run(engines: engines, fixtures: Bundle.main.url(forResource: "Fixtures", withExtension: nil))
    }

    // MARK: Settings

    /// Deletes every pack and goes back to Setup. Only from Start, so no session runs.
    func deleteModels() async {
        guard session == nil, !diagnostics.isRunning else { return }
        downloadTask?.cancel()
        engines = nil
        voice = nil
        loading = .idle
        setup = .checking
        var failure: String?
        for pack in Self.packs {
            do {
                // Stops the pack's transfers and waits for them before removing anything.
                try await store.delete(pack)
            } catch {
                failure = describe(error)
            }
        }
        await checkFiles()
        if let failure {
            setup = .failed(failure)
        }
    }

    /// What each pack's folder takes on disk, LiteRT-LM's cache included.
    func storageUsed() async -> [StorageItem] {
        let folders = Self.packs.map { (id: $0.id, name: Self.name(of: $0), folder: store.folder(for: $0)) }
        return await Task.detached(priority: .utility) {
            folders.map { StorageItem(id: $0.id, name: $0.name, bytes: Self.allocatedSize(of: $0.folder)) }
        }.value
    }

    static func name(of pack: ModelPack) -> String {
        switch pack.id {
        case ModelCatalog.gemmaE2B.id: "Gemma 4 E2B"
        case ModelCatalog.kokoro.id: "Kokoro voice"
        default: pack.id
        }
    }

    private nonisolated static func allocatedSize(of folder: URL) -> Int64 {
        let keys: [URLResourceKey] = [.isRegularFileKey, .totalFileAllocatedSizeKey, .fileAllocatedSizeKey]
        guard let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: keys) else { return 0 }
        var total: Int64 = 0
        for case let file as URL in files {
            guard let values = try? file.resourceValues(forKeys: Set(keys)), values.isRegularFile == true else { continue }
            total += Int64(values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? 0)
        }
        return total
    }
}
