import Foundation

/// Downloads, verifies and locates model files under one directory: the app's
/// Application Support/Models.
///
/// - **Layout:** each pack has its own folder, "<directory>/<pack id>/", so packs
///   can use the same file names and deleting a pack removes its folder. Anything
///   else that belongs to a pack goes in that folder too, such as LiteRT-LM's cache.
/// - **Resuming:** a file is written to "<name>.part". After an interruption,
///   even one that spans app launches, the download continues with an HTTP range
///   request.
/// - **Verification:** nothing counts as ready until its size and SHA-256 match
///   the pinned values. sherpa-onnx kills the process on a bad model file instead
///   of throwing, so this check matters. A "<name>.sha256" marker records a passed
///   check, so launches don't re-hash gigabytes.
/// - **Backup:** the directory is excluded from backup.
/// - **Calls at the same time:** callers that need the same file share one
///   transfer, and each gets its result. A cancelled caller stops waiting at once,
///   but the transfer goes on while anyone still waits for it, so a SwiftUI `.task`
///   that restarts rejoins it, or resumes from the partial file. `delete` stops the
///   pack's transfers, and waits until they have, before it removes anything.
/// - **One store per directory:** all of that is coordinated inside one instance.
///   Two stores on the same directory would write over each other's files, so the
///   app makes one and shares it.
public actor ModelStore {
    public nonisolated let directory: URL
    private let session: URLSession
    private let availableSpace: @Sendable (URL) throws -> Int64?

    /// Transfers in flight, by the file's location.
    private var transfers: [URL: Transfer] = [:]
    /// Deletes in flight, by pack id. A download of the pack waits for its delete.
    private var deletions: [String: Task<Void, any Error>] = [:]
    /// Deletes so far, by pack id. A download that sees the count change stops,
    /// rather than fill the folder of a pack deleted under it.
    private var deletionCounts: [String: Int] = [:]

    /// Kept free on top of the download itself.
    public static let spaceMargin: Int64 = 256 * 1024 * 1024

    /// - Parameter availableSpace: the free space on the volume holding a URL, or
    ///   nil when it's unknown, which skips the space check.
    public init(
        directory: URL,
        configuration: URLSessionConfiguration = .default,
        availableSpace: @escaping @Sendable (URL) throws -> Int64? = ModelStore.volumeAvailableSpace
    ) {
        self.directory = directory
        self.session = URLSession(configuration: configuration)
        self.availableSpace = availableSpace
    }

    /// The pack's folder. The pack's id names it, so the id must be a plain file name.
    public nonisolated func folder(for pack: ModelPack) -> URL {
        precondition(
            !pack.id.isEmpty && !pack.id.contains("/") && pack.id != "." && pack.id != "..",
            "A pack's id names its folder, so it must be a plain file name: \"\(pack.id)\""
        )
        return directory.appendingPathComponent(pack.id, isDirectory: true)
    }

    /// Where one of the pack's files lives once it's downloaded.
    public nonisolated func location(of file: ModelFile, in pack: ModelPack) -> URL {
        folder(for: pack).appendingPathComponent(file.name)
    }

    /// True when every file is present at its pinned size and has passed the hash check.
    public func isReady(_ pack: ModelPack) -> Bool {
        storedFiles(of: pack).allSatisfy(\.isVerified)
    }

    /// Downloads and verifies whatever the pack is missing, resuming partial files.
    ///
    /// Throws `CancellationError` when the calling task is cancelled, or when the
    /// pack is deleted meanwhile. A failed download throws a `ModelStoreError`, a
    /// `URLError`, or a file system error, and calling again resumes it.
    ///
    /// - Parameter progress: called once at the start, counting the bytes already
    ///   on disk, then as the download goes: about every 100 ms or 1% of the pack,
    ///   whenever a file is complete, and with `.verifying` while a file is hashed.
    ///   It runs on a background thread (URLSession's delegate queue, or a Swift
    ///   concurrency thread), never the main one, and calls never overlap. Hop to
    ///   the main actor to update the UI, and return quickly: the download waits.
    public func download(
        _ pack: ModelPack,
        progress: @escaping @Sendable (DownloadProgress) -> Void = { _ in }
    ) async throws {
        // A cancelled caller touches nothing: no folders, no start report. Checked
        // again after a delete, which can take a moment.
        try Task.checkCancellation()
        while let deletion = deletions[pack.id] {
            _ = await deletion.result
        }
        try Task.checkCancellation()
        let deletionCount = deletionCounts[pack.id, default: 0]
        try prepareDirectory()
        try FileManager.default.createDirectory(at: folder(for: pack), withIntermediateDirectories: true)
        let files = storedFiles(of: pack)
        let pending = files.filter { !$0.isVerified }
        try checkSpace(for: pending)

        let reports = PackProgress(
            total: pack.totalSize,
            bytesOnDisk: Dictionary(uniqueKeysWithValues: files.map { ($0.file.name, $0.bytesOnDisk) }),
            report: progress
        )
        reports.start()
        for stored in pending {
            guard deletionCounts[pack.id, default: 0] == deletionCount else { throw CancellationError() }
            if !stored.isVerified {  // unless another caller's transfer just finished it
                try await waitForTransfer(of: stored) { reports.update(stored.file, with: $0) }
            }
        }
    }

    /// Removes the pack's folder: its files, partial downloads and markers, and
    /// anything else kept there. Transfers for the pack are stopped first, and their
    /// callers get `CancellationError`.
    public func delete(_ pack: ModelPack) async throws {
        while let deletion = deletions[pack.id] {
            _ = await deletion.result
        }
        let deletion = Task { try await stopTransfersAndRemoveFolder(of: pack) }
        deletions[pack.id] = deletion
        try await deletion.value
    }

    /// The space left for important data on the volume holding `url`, or the plain
    /// free space when the volume doesn't say. Nil when it says neither.
    public static let volumeAvailableSpace: @Sendable (URL) throws -> Int64? = { url in
        let values = try url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
        return values.volumeAvailableCapacityForImportantUsage ?? values.volumeAvailableCapacity.map(Int64.init)
    }

    /// How many callers are waiting for the file's transfer, so tests can line them up.
    func waitingCallers(for file: ModelFile, in pack: ModelPack) -> Int {
        transfers[location(of: file, in: pack)]?.waiters.count ?? 0
    }

    /// Waits for the file's transfer, and starts one unless it's running. A cancelled
    /// caller stops waiting at once; the transfer stops when nobody waits for it.
    private func waitForTransfer(of stored: StoredFile, events: @escaping @Sendable (TransferEvent) -> Void) async throws {
        let waiter = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                join(stored, as: waiter, continuation: continuation, events: events)
            }
        } onCancel: {
            Task { await self.stopWaiting(waiter, for: stored.url) }
        }
    }

    private func join(
        _ stored: StoredFile,
        as waiter: UUID,
        continuation: CheckedContinuation<Void, any Error>,
        events: @escaping @Sendable (TransferEvent) -> Void
    ) {
        guard !Task.isCancelled else {
            continuation.resume(throwing: CancellationError())
            return
        }
        let transfer = runningTransfer(of: stored)
        transfer.waiters[waiter] = continuation
        transfer.progress.add(waiter, events)
    }

    /// The file's transfer, started now unless one is running. A new one first waits
    /// for one that's stopping, so two never write the same file.
    private func runningTransfer(of stored: StoredFile) -> Transfer {
        if let transfer = transfers[stored.url], !transfer.isStopping {
            return transfer
        }
        let stopping = transfers[stored.url]?.job
        let id = UUID()
        let progress = TransferProgress()
        let session = session
        // Detached, so hashing runs off this actor and doesn't hold up its callers.
        let job = Task.detached(priority: Task.currentPriority) {
            await stopping?.value
            let result: Result<Void, any Error>
            do {
                try await stored.obtain(session: session) { progress.send($0) }
                result = .success(())
            } catch {
                result = .failure(error)
            }
            await self.finish(stored.url, id: id, with: result)
        }
        let transfer = Transfer(id: id, job: job, progress: progress)
        transfers[stored.url] = transfer
        return transfer
    }

    /// Gives every waiting caller the transfer's result.
    private func finish(_ key: URL, id: UUID, with result: Result<Void, any Error>) {
        guard let transfer = transfers[key], transfer.id == id else { return }
        transfers[key] = nil
        transfer.resumeAll(with: result)
    }

    private func stopWaiting(_ waiter: UUID, for key: URL) {
        guard let transfer = transfers[key], let continuation = transfer.waiters.removeValue(forKey: waiter) else {
            return
        }
        transfer.progress.remove(waiter)
        continuation.resume(throwing: CancellationError())
        if transfer.waiters.isEmpty {
            transfer.stop()
        }
    }

    /// Stops every transfer into the pack's folder, not only those of the files this
    /// pack value lists: the folder belongs to the id, which other values share.
    private func stopTransfersAndRemoveFolder(of pack: ModelPack) async throws {
        defer { deletions[pack.id] = nil }
        deletionCounts[pack.id, default: 0] += 1
        let folder = folder(for: pack)
        let inFolder = transfers.filter { $0.key.deletingLastPathComponent().path == folder.path }.values
        for transfer in inFolder {
            transfer.resumeAll(with: .failure(CancellationError()))
            transfer.stop()
        }
        for transfer in inFolder {
            await transfer.job.value
        }
        if FileManager.default.fileExists(atPath: folder.path) {
            try FileManager.default.removeItem(at: folder)
        }
    }

    /// Checks there's room for what the files still need, plus the margin. Bytes
    /// already on disk count, except a ".part" bigger than its file, which is
    /// downloaded again. Skipped when nothing needs downloading or the free space
    /// is unknown.
    private func checkSpace(for pending: [StoredFile]) throws {
        let needed = pending.reduce(0) { $0 + $1.file.size - $1.bytesOnDisk }
        guard needed > 0, let available = try availableSpace(directory) else { return }
        guard needed + Self.spaceMargin <= available else {
            throw ModelStoreError.notEnoughSpace(needed: needed + Self.spaceMargin, available: available)
        }
    }

    private func storedFiles(of pack: ModelPack) -> [StoredFile] {
        pack.files.map { StoredFile(file: $0, url: location(of: $0, in: pack)) }
    }

    private func prepareDirectory() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var url = directory
        try url.setResourceValues(values)
    }
}

/// One file's transfer, and the callers waiting for it. Only the store touches it.
private final class Transfer {
    let id: UUID
    let job: Task<Void, Never>
    let progress: TransferProgress
    var waiters: [UUID: CheckedContinuation<Void, any Error>] = [:]
    /// Cancelled and ending. A caller that comes now starts a new transfer, which
    /// waits for this one to end.
    private(set) var isStopping = false

    init(id: UUID, job: Task<Void, Never>, progress: TransferProgress) {
        self.id = id
        self.job = job
        self.progress = progress
    }

    func stop() {
        isStopping = true
        job.cancel()
    }

    func resumeAll(with result: Result<Void, any Error>) {
        for (waiter, continuation) in waiters {
            progress.remove(waiter)
            continuation.resume(with: result)
        }
        waiters = [:]
    }
}
