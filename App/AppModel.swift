import Foundation
import GemmaEngine
import KokoroEngine
import ModelStore
import Observation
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
        case loading(since: Date)
        case failed(String)
        case loaded
    }

    /// Application Support/Models, one folder per pack.
    let store = ModelStore(directory: URL.applicationSupportDirectory.appending(path: "Models", directoryHint: .isDirectory))
    private(set) var setup = Setup.checking
    /// The ids of the packs that are downloaded and verified.
    private(set) var readyPacks: Set<String> = []
    private(set) var loading = Loading.idle
    private(set) var engines: Engines?

    /// The last direction, kept across launches.
    var direction: Direction {
        get { storedDirection }
        set {
            storedDirection = newValue
            UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: Keys.direction)
        }
    }

    /// The loudness threshold, kept across launches and clamped to `thresholdRange`.
    var micThreshold: Double {
        get { storedThreshold }
        set {
            storedThreshold = min(max(newValue, Self.thresholdRange.lowerBound), Self.thresholdRange.upperBound)
            UserDefaults.standard.set(storedThreshold, forKey: Keys.threshold)
        }
    }

    private var storedDirection: Direction
    private var storedThreshold: Double
    @ObservationIgnored private var downloadTask: Task<Void, Never>?
    /// Made once, from a verified pack, and kept until the pack is deleted: each voice
    /// loads its own 330 MB, and espeak-ng starts only once per process.
    @ObservationIgnored private var voice: (voice: SherpaKokoroVoice, seconds: Double)?

    private enum Keys {
        static let direction = "direction"
        static let threshold = "micThreshold"
    }

    init() {
        let saved = UserDefaults.standard.data(forKey: Keys.direction).flatMap { try? JSONDecoder().decode(Direction.self, from: $0) }
        storedDirection = saved.flatMap { $0.source == $0.target ? nil : $0 } ?? Direction(source: .english, target: .spanish)
        let threshold = UserDefaults.standard.object(forKey: Keys.threshold) as? Double ?? Self.defaultThreshold
        storedThreshold = min(max(threshold, Self.thresholdRange.lowerBound), Self.thresholdRange.upperBound)
    }

    // MARK: Files

    /// Checks the files, then loads the engines if they're all there.
    func launch() async {
        guard setup == .checking else { return }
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

    /// Loads the voice, then Gemma. A failure shows on the Preparing screen, with Retry.
    func loadEngines() async {
        guard setup == .ready, engines == nil else { return }
        if case .loading = loading { return }
        loading = .loading(since: .now)
        ScreenAwake.hold(.loading)
        defer { ScreenAwake.release(.loading) }
        do {
            // sherpa-onnx ends the process on some corrupt files instead of throwing, so the
            // voice is made only from a verified pack. An unchecked one would crash every
            // launch, before Setup could repair the files.
            guard await store.isReady(ModelCatalog.kokoro), await store.isReady(Self.gemmaPack) else {
                loading = .idle
                await checkFiles()
                return
            }
            let voice = try await loadedVoice()
            guard let file = Self.gemmaPack.files.first else { throw AppError.missingResource(Self.gemmaPack.id) }
            let model = try await Engines.loadModel(
                store.location(of: file, in: Self.gemmaPack),
                cacheDirectory: store.folder(for: Self.gemmaPack).appending(path: "litert-cache", directoryHint: .isDirectory)
            )
            engines = Engines(
                model: model.model,
                voice: voice.voice,
                modelName: file.name,
                modelLoadSeconds: model.seconds,
                voiceLoadSeconds: voice.seconds
            )
            loading = .loaded
        } catch {
            loading = .failed(describe(error))
        }
    }

    func retryLoading() {
        guard case .failed = loading else { return }
        loading = .idle
        Task { await loadEngines() }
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
}
