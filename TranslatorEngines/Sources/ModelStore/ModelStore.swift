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
public actor ModelStore {
    public nonisolated let directory: URL
    private let session: URLSession
    private let availableSpace: @Sendable (URL) throws -> Int64

    /// Kept free on top of the download itself.
    public static let spaceMargin: Int64 = 256 * 1024 * 1024

    public init(
        directory: URL,
        configuration: URLSessionConfiguration = .default,
        availableSpace: @escaping @Sendable (URL) throws -> Int64 = ModelStore.volumeAvailableSpace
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
    /// `progress` receives the pack's bytes on disk so far and its total size.
    public func download(
        _ pack: ModelPack,
        progress: @escaping @Sendable (_ done: Int64, _ total: Int64) -> Void = { _, _ in }
    ) async throws {
        try prepareDirectory()
        try FileManager.default.createDirectory(at: folder(for: pack), withIntermediateDirectories: true)
        let files = storedFiles(of: pack)
        let pending = files.filter { !$0.isVerified }
        let needed = pending.reduce(0) { $0 + $1.file.size - min($1.partialSize, $1.file.size) }
        let available = try availableSpace(directory)
        guard needed + Self.spaceMargin <= available else {
            throw ModelStoreError.notEnoughSpace(needed: needed + Self.spaceMargin, available: available)
        }

        var finished = files.filter(\.isVerified).reduce(0) { $0 + $1.file.size }
        for stored in pending {
            let before = finished
            try await stored.fetch(session: session) { onDisk in progress(before + onDisk, pack.totalSize) }
            try stored.verify()
            finished += stored.file.size
            progress(finished, pack.totalSize)
        }
    }

    /// Removes the pack's folder: its files, partial downloads and markers, and
    /// anything else kept there.
    public func delete(_ pack: ModelPack) throws {
        let folder = folder(for: pack)
        if FileManager.default.fileExists(atPath: folder.path) {
            try FileManager.default.removeItem(at: folder)
        }
    }

    /// The space left for important data on the volume holding `url`.
    public static let volumeAvailableSpace: @Sendable (URL) throws -> Int64 = { url in
        let values = try url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values.volumeAvailableCapacityForImportantUsage ?? 0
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
