import CryptoKit
import Foundation

/// One of a pack's files on disk, in the pack's folder: "<name>" once it's
/// downloaded, "<name>.part" while it downloads, and "<name>.sha256", the marker
/// that records a passed hash check.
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

    /// Brings the file to verified, unless it already is: fetches what's missing,
    /// then checks it. The store runs this off its actor, since hashing gigabytes
    /// takes seconds.
    func obtain(session: URLSession, progress: @escaping @Sendable (Int64) -> Void) async throws {
        try Task.checkCancellation()
        guard !isVerified else { return }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try await fetch(session: session, progress: progress)
        try verify()
    }

    private func fetch(session: URLSession, progress: @escaping @Sendable (Int64) -> Void) async throws {
        var offset = partialSize
        if offset > file.size {
            try FileManager.default.removeItem(at: part)
            offset = 0
        }
        if offset < file.size {
            try await FileDownload.run(from: file.url, appendingTo: part, offset: offset, session: session, progress: progress)
        }
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
        try FileManager.default.moveItem(at: part, to: url)
    }

    /// Checks size and hash. A file that fails is deleted, so the next attempt starts clean.
    private func verify() throws {
        let size = Self.size(of: url) ?? 0
        guard size == file.size else {
            try? FileManager.default.removeItem(at: url)
            throw ModelStoreError.wrongSize(file: file.name, expected: file.size, actual: size)
        }
        guard try Self.sha256(of: url) == file.sha256 else {
            try? FileManager.default.removeItem(at: url)
            throw ModelStoreError.wrongHash(file: file.name)
        }
        try Data(file.sha256.utf8).write(to: marker, options: .atomic)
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
