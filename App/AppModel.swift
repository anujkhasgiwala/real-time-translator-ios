import Foundation
import GemmaEngine
import ModelStore
import Observation
import os
import SupertonicEngine
import SwiftUI
import TranslatorCore

/// The app's state: the one `ModelStore`, the downloads, the engines, and the settings
/// that outlive a launch.
@MainActor @Observable
final class AppModel {
    /// What the app downloads, in order. The voice goes first: it's small, so a broken
    /// connection shows up early.
    static let packs = [ModelCatalog.supertonic, ModelCatalog.gemmaE2B]
    static let gemmaPack = ModelCatalog.gemmaE2B
    static var downloadSize: Int64 { packs.reduce(0) { $0 + $1.totalSize } }

    /// How many earlier phrases go with each one as context, when that's on. The svc keeps 10;
    /// fewer make each prompt shorter, so Gemma starts sooner, and 3 still carry what was
    /// just said.
    static let contextPhrases = 3
    /// The context in a group conversation: with several people talking, the last 3 phrases
    /// can all be one person's, so a few more keep the others' in view.
    static let groupContextPhrases = 5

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
    /// Past sessions, in Application Support/History. Nothing leaves the iPhone.
    let history = ConversationHistory(directory: URL.applicationSupportDirectory.appending(path: "History", directoryHint: .isDirectory))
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

    /// Whether each phrase goes to Gemma with the session's last `contextPhrases` phrases as
    /// context, as the svc does with 10. On by default: the pipeline's prompt marks them as
    /// reference only, so E2B no longer repeats them in its answer. Kept across launches.
    var usesContext: Bool {
        get { storedUsesContext }
        set {
            storedUsesContext = newValue
            UserDefaults.standard.set(newValue, forKey: Keys.usesContext)
        }
    }

    /// Whether Gemma writes the translation before the transcript, so the voice starts sooner.
    /// On by default. On the Mac, over 150 phrases, it kept 28 of 30 numbers where the
    /// transcript first kept 30, and its Hindi transcripts were sometimes romanized. Kept
    /// across launches, and applies from the next Start.
    var translatesFirst: Bool {
        get { storedTranslatesFirst }
        set {
            storedTranslatesFirst = newValue
            UserDefaults.standard.set(newValue, forKey: Keys.translatesFirst)
        }
    }

    /// Whether translations are spoken, or only shown. Text only keeps the mic open the whole
    /// time: while the phone speaks, the mic is held closed, and in a group whatever the next
    /// person says then is lost. Kept across launches, and applies from the next Start.
    var speaksTranslations: Bool {
        get { storedSpeaksTranslations }
        set {
            storedSpeaksTranslations = newValue
            UserDefaults.standard.set(newValue, forKey: Keys.speaksTranslations)
        }
    }

    /// Several people speak the source language: Gemma is told the audio may hold more than
    /// one of them, it gets more context, and the mic's automatic gain is off, so it doesn't
    /// turn down whoever is farther away. Kept across launches, and applies from the next Start.
    var groupConversation: Bool {
        get { storedGroupConversation }
        set {
            storedGroupConversation = newValue
            UserDefaults.standard.set(newValue, forKey: Keys.groupConversation)
        }
    }

    /// Whether Gemma loads with its vision encoder, for translating photos. Off by default: it
    /// takes more memory, which every session would pay for. Changing it reloads Gemma.
    var translatesImages: Bool {
        get { storedTranslatesImages }
        set {
            guard newValue != storedTranslatesImages else { return }
            storedTranslatesImages = newValue
            UserDefaults.standard.set(newValue, forKey: Keys.translatesImages)
            reloadEngines()
        }
    }

    /// Whether sessions are saved to History. On by default. Kept across launches.
    var savesHistory: Bool {
        get { storedSavesHistory }
        set {
            storedSavesHistory = newValue
            UserDefaults.standard.set(newValue, forKey: Keys.savesHistory)
        }
    }

    /// Names the user expects to come up, one per line or comma, so Gemma spells them right.
    /// Kept across launches, and applies from the next Start.
    var namesList: String {
        get { storedNamesList }
        set {
            storedNamesList = newValue
            UserDefaults.standard.set(newValue, forKey: Keys.namesList)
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

    /// LiteRT-LM's speculative decoding for Gemma, still experimental there. On by default,
    /// when the drafter loads with Gemma. Kept across launches, and applies from the next phrase.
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
    private var storedTranslatesFirst: Bool
    private var storedTheme: SoundscapeTheme
    private var storedSpeculativeDecoding: Bool
    private var storedSpeaksTranslations: Bool
    private var storedGroupConversation: Bool
    private var storedTranslatesImages: Bool
    private var storedSavesHistory: Bool
    private var storedNamesList: String
    @ObservationIgnored private var didLaunch = false
    @ObservationIgnored private var didRunLaunchDiagnostics = false
    @ObservationIgnored private var downloadTask: Task<Void, Never>?
    /// Made from a verified pack, and kept until Translator goes to the background or the
    /// pack is deleted.
    @ObservationIgnored private var voice: (voice: SupertonicVoice, seconds: Double)?
    @ObservationIgnored private var isInBackground = false
    /// Translator is on screen and can take input: not behind Control Center, a call or the
    /// app switcher.
    @ObservationIgnored private var isSceneActive = true
    @ObservationIgnored private var isStartingSession = false
    /// A session stopping because Translator left the screen. The engines are freed after it.
    @ObservationIgnored private var sessionStop: Task<Void, Never>?
    /// The last unload, which a load waits for.
    @ObservationIgnored private var unload: Task<Void, Never>?
    /// The warm-up after a load, stopped when Translator leaves the screen: the GPU is off
    /// limits in the background.
    @ObservationIgnored private var warmUp: Task<Void, Never>?
    #if os(iOS)
    @ObservationIgnored private let stallWatch = StallWatch()
    #endif

    private enum Keys {
        static let direction = "direction"
        static let threshold = "micThreshold"
        static let usesContext = "usesContext"
        static let translatesFirst = "translatesFirst"
        static let theme = "theme"
        // A new key, so the old setting, off by default, doesn't carry over.
        static let speculativeDecoding = "usesSpeculativeDecoding"
        static let speaksTranslations = "speaksTranslations"
        static let groupConversation = "groupConversation"
        static let translatesImages = "translatesImages"
        static let savesHistory = "savesHistory"
        static let namesList = "namesList"
    }

    init() {
        let saved = UserDefaults.standard.data(forKey: Keys.direction).flatMap { try? JSONDecoder().decode(Direction.self, from: $0) }
        storedDirection = saved.flatMap { $0.source == $0.target ? nil : $0 } ?? Direction(source: .english, target: .spanish)
        let threshold = UserDefaults.standard.object(forKey: Keys.threshold) as? Double ?? Self.defaultThreshold
        storedThreshold = min(max(threshold, Self.thresholdRange.lowerBound), Self.thresholdRange.upperBound)
        storedUsesContext = UserDefaults.standard.object(forKey: Keys.usesContext) as? Bool ?? true
        storedTranslatesFirst = UserDefaults.standard.object(forKey: Keys.translatesFirst) as? Bool ?? true
        storedTheme = UserDefaults.standard.string(forKey: Keys.theme).flatMap(SoundscapeTheme.init(rawValue:)) ?? .neon
        storedSpeculativeDecoding = UserDefaults.standard.object(forKey: Keys.speculativeDecoding) as? Bool ?? true
        storedSpeaksTranslations = UserDefaults.standard.object(forKey: Keys.speaksTranslations) as? Bool ?? true
        storedGroupConversation = UserDefaults.standard.object(forKey: Keys.groupConversation) as? Bool ?? false
        storedTranslatesImages = UserDefaults.standard.object(forKey: Keys.translatesImages) as? Bool ?? false
        storedSavesHistory = UserDefaults.standard.object(forKey: Keys.savesHistory) as? Bool ?? true
        storedNamesList = UserDefaults.standard.string(forKey: Keys.namesList) ?? ""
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
        await removeKokoro()
        await checkFiles()
        if setup == .ready {
            await loadEngines()
        }
    }

    /// Deletes Kokoro's files, about 350 MB that nothing uses since Supertonic replaced it.
    private func removeKokoro() async {
        guard FileManager.default.fileExists(atPath: store.folder(for: ModelCatalog.kokoro).path) else { return }
        do {
            try await store.delete(ModelCatalog.kokoro)
            PerfLog.note("deleted Kokoro's files")
        } catch {
            PerfLog.note("couldn't delete Kokoro's files: \(describe(error))")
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
            // The engines are made only from verified packs, so a damaged file goes back to
            // Setup to be fetched again instead of failing every launch.
            guard await store.isReady(ModelCatalog.supertonic), await store.isReady(Self.gemmaPack) else {
                loading = .idle
                await checkFiles()
                return
            }
            guard let file = Self.gemmaPack.files.first else { throw AppError.missingResource(Self.gemmaPack.id) }
            let modelURL = store.location(of: file, in: Self.gemmaPack)
            // The voice is CPU work, so it overlaps Gemma's file reads and GPU setup.
            async let voiceLoad = loadedVoice()
            var settings = Engines.gemmaSettings
            settings.loadsDrafter = usesSpeculativeDecoding
            settings.loadsVision = translatesImages
            async let modelLoad = Engines.loadModel(modelURL, cacheDirectory: cacheDirectory, settings: settings)
            let (voice, model) = try await (voiceLoad, modelLoad)
            model.model.usesSpeculativeDecoding = usesSpeculativeDecoding
            engines = Engines(
                model: model.model,
                voice: voice.voice,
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
        if let engines {
            let warming = Task.detached(priority: .userInitiated) { await Self.warmUp(engines) }
            warmUp = warming
            await warming.value
            warmUp = nil
        }
        // Image translation was switched while this load ran: load again to match it.
        if let engines, engines.model.settings.loadsVision != translatesImages {
            reloadEngines()
            return
        }
        if Self.runsDiagnosticsAtLaunch, !didRunLaunchDiagnostics {
            didRunLaunchDiagnostics = true
            showsLaunchDiagnostics = true
            runDiagnostics()
        }
    }

    /// Runs a bundled recording through Gemma and a sentence through the voice, unheard, so a
    /// session's first phrase doesn't pay for their first run: on the phone its text took 1.5 s
    /// where the next phrase's took 0.6. Start works meanwhile.
    private nonisolated static func warmUp(_ engines: Engines) async {
        guard let url = Bundle.main.url(forResource: "en-01", withExtension: "wav", subdirectory: "Fixtures/wav"),
              let wav = try? Data(contentsOf: url)
        else { return }
        let start = ContinuousClock.now
        let direction = Direction(source: .english, target: .spanish)
        let prompts = TranslationPipeline.Configuration(direction: direction).prompts.build(context: [], direction: direction)
        do {
            // Cancelling the task ends the stream, which stops Gemma.
            for try await _ in engines.model.translate(audioWAV: wav, systemPrompt: prompts.system, userPrompt: prompts.user) {}
            try Task.checkCancellation()
            _ = try await engines.voice.synthesize("Hola, ¿cómo estás?", language: .spanish)
            PerfLog.note("warmed up in \(Format.seconds(start.duration(to: .now).asSeconds))")
        } catch is CancellationError {
            PerfLog.note("warm-up stopped")
        } catch {
            PerfLog.note("warm-up failed: \(error)")
        }
    }

    /// Frees the engines and loads them again, for a setting that's fixed at load. Only from
    /// Start: never during a session or Diagnostics.
    private func reloadEngines() {
        guard session == nil, !diagnostics.isRunning else { return }
        warmUp?.cancel()
        unloadEngines()
        Task { await loadEngines() }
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
    private func loadedVoice() async throws -> (voice: SupertonicVoice, seconds: Double) {
        if let voice { return voice }
        let made = try await Engines.makeVoice(directory: store.folder(for: ModelCatalog.supertonic))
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
            contextSize: usesContext ? (groupConversation ? Self.groupContextPhrases : Self.contextPhrases) : 0,
            translatesFirst: translatesFirst,
            speaks: speaksTranslations,
            groupConversation: groupConversation,
            names: PromptBuilder.names(from: namesList),
            history: savesHistory ? history : nil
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
        PerfLog.noteMemory("session started, context \(usesContext ? "on" : "off"), translation first \(translatesFirst ? "on" : "off"), "
            + "speculative decoding \(usesSpeculativeDecoding ? "on" : "off"), "
            + "\(speaksTranslations ? "voice" : "text only"), group \(groupConversation ? "on" : "off")")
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
        warmUp?.cancel()
    }

    /// What the app is doing, for the stall notes.
    private var activity: String {
        if case .loading = loading { return "while loading the models" }
        if let session, session.isRunning { return "during a session, \(session.status)" }
        return ""
    }

    /// Translates the text in a photo, streaming Gemma's answer. Nil when the engines aren't
    /// loaded with vision, or while a session or Diagnostics has them.
    func translateImage(_ jpeg: Data) -> AsyncThrowingStream<String, Error>? {
        guard let engines, translatesImages, engines.model.settings.loadsVision, session == nil, !diagnostics.isRunning
        else { return nil }
        let prompts = ImageTranslation.prompts(direction: direction)
        return engines.model.translateImage(imageData: jpeg, systemPrompt: prompts.system, userPrompt: prompts.user)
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
        case ModelCatalog.supertonic.id: "Supertonic voice"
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
