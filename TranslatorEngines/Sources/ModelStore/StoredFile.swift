import CryptoKit
import Foundation

/// One of a pack's files on disk, in the pack's folder: "<name>" once it's
/// downloaded, "<name>.part" while it downloads, and "<name>.sha256", the marker
/// that records a passed hash check.
///
/// A file only takes its place at "<name>" once its hash has passed, so a kill at
/// any point leaves either a ".part" to resume or a complete file to hash again.
struct StoredFile: Sendable {
    let file: ModelFile
    /// Where the finished file lives.
    let url: URL

    var part: URL { url.appendingPathExtension("part") }
    var marker: URL { url.appendingPathExtension("sha256") }

    /// Present at the pinned size, with the marker of a passed hash check.
    var isVerified: Bool {
        Self.size(of: url) == file.size
            && (try? String(contentsOf: marker, encoding: .utf8)) == file.sha256
    }

    var partialSize: Int64 { Self.size(of: part) ?? 0 }

    /// The bytes already on disk that won't be downloaded again: all of a complete
    /// file that's only missing its marker, or a ".part" no bigger than the file.
    var bytesOnDisk: Int64 {
        if Self.size(of: url) == file.size { return file.size }
        let partial = partialSize
        return partial <= file.size ? partial : 0
    }

    /// Brings the file to verified, unless it already is, and tells `events` how
    /// it's going. The store runs this off its actor, since hashing gigabytes takes
    /// seconds.
    func obtain(session: URLSession, events: @escaping @Sendable (TransferEvent) -> Void) async throws {
        try Task.checkCancellation()
        guard !isVerified else { return }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        // A marker left from an earlier copy mustn't vouch for whatever comes next.
        try Self.removeIfPresent(marker)
        if try keepCompleteFile(events: events) { return }
        try await fetch(session: session) { events(.onDisk($0)) }
        events(.verifying)
        try moveIntoPlaceIfItsHashPasses()
    }

    /// A complete file without a marker, as a kill during hashing leaves it, is
    /// hashed rather than downloaded again. Says whether it passed. Any other file
    /// in its place is deleted.
    private func keepCompleteFile(events: @Sendable (TransferEvent) -> Void) throws -> Bool {
        guard let size = Self.size(of: url) else { return false }
        if size == file.size {
            events(.verifying)
            if try Self.sha256(of: url) == file.sha256 {
                try writeMarker()
                try Self.removeIfPresent(part)
                return true
            }
        }
        try FileManager.default.removeItem(at: url)
        return false
    }

    /// Downloads into ".part", resuming what's there, and checks it came out the
    /// pinned size. A short part is kept, to resume later; a long one is deleted.
    private func fetch(session: URLSession, progress: @escaping @Sendable (Int64) -> Void) async throws {
        var offset = partialSize
        if offset > file.size {  // can't be the start of this file
            try FileManager.default.removeItem(at: part)
            offset = 0
        }
        if offset < file.size {
            do {
                try await download(from: offset, session: session, progress: progress)
            } catch is FileDownload.MismatchedRange {
                // The server sent another part of the file, or of another file.
                try FileManager.default.removeItem(at: part)
                try await download(from: 0, session: session, progress: progress)
            }
        }
        let onDisk = partialSize
        if onDisk > file.size {
            try FileManager.default.removeItem(at: part)
        }
        guard onDisk == file.size else {
            throw ModelStoreError.wrongSize(file: file.name, expected: file.size, actual: onDisk)
        }
    }

    private func download(from offset: Int64, session: URLSession, progress: @escaping @Sendable (Int64) -> Void) async throws {
        try await FileDownload.run(
            from: file.url, appendingTo: part, offset: offset, expectedSize: file.size, session: session, progress: progress
        )
    }

    /// Hashes ".part" before it takes the file's place, then writes the marker. A
    /// part that fails is deleted, so the next attempt starts clean.
    private func moveIntoPlaceIfItsHashPasses() throws {
        guard try Self.sha256(of: part) == file.sha256 else {
            try FileManager.default.removeItem(at: part)
            throw ModelStoreError.wrongHash(file: file.name)
        }
        try Self.removeIfPresent(url)
        try FileManager.default.moveItem(at: part, to: url)
        try writeMarker()
    }

    private func writeMarker() throws {
        try Data(file.sha256.utf8).write(to: marker, options: .atomic)
    }

    private static func removeIfPresent(_ url: URL) throws {
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
    }

    /// Nil when there's no file.
    static func size(of url: URL) -> Int64? {
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        return (attributes?[.size] as? NSNumber)?.int64Value
    }

    /// Hashes the file in 4 MB chunks, read with read(2) into one reused buffer, and
    /// stops between chunks when the task is cancelled, since gigabytes take seconds.
    ///
    /// Not `FileHandle.read(upToCount:)`: each chunk it returns is autoreleased, and
    /// nothing is freed until the synchronous job ends. Hashing 2 GiB that way peaked
    /// at 2 GB of memory, enough to get the app killed on the phone.
    static func sha256(of url: URL) throws -> String {
        let descriptor = open(url.path, O_RDONLY)
        guard descriptor >= 0 else { throw POSIXError.current }
        defer { close(descriptor) }
        let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: 4 * 1024 * 1024, alignment: 16)
        defer { buffer.deallocate() }

        var hasher = SHA256()
        while true {
            try Task.checkCancellation()
            let count = read(descriptor, buffer.baseAddress, buffer.count)
            if count == 0 { break }
            guard count > 0 else {
                if errno == EINTR { continue }
                throw POSIXError.current
            }
            hasher.update(bufferPointer: UnsafeRawBufferPointer(rebasing: buffer[..<count]))
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

extension POSIXError {
    /// The error in `errno`.
    static var current: POSIXError { POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
}
