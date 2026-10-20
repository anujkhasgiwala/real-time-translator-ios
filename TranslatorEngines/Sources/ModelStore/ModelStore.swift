import CryptoKit
import Foundation

public enum ModelStoreError: Error, Equatable {
    /// The volume lacks room for the rest of the download plus a safety margin.
    case notEnoughSpace(needed: Int64, available: Int64)
    /// The server answered with something other than 200 or 206.
    case badStatus(Int)
    /// The finished file isn't the pinned size.
    case wrongSize(file: String, expected: Int64, actual: Int64)
    /// The finished file's SHA-256 isn't the pinned one.
    case wrongHash(file: String)
}

/// Downloads, verifies and locates model files in one directory: the app's
/// Application Support/Models.
///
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

    /// Where a file lives once it's downloaded.
    public nonisolated func location(of file: ModelFile) -> URL {
        directory.appendingPathComponent(file.name)
    }

    /// True when every file is present at its pinned size and has passed the hash check.
    public func isReady(_ pack: ModelPack) -> Bool {
        pack.files.allSatisfy(isVerified)
    }

    /// Downloads and verifies whatever the pack is missing, resuming partial files.
    /// `progress` receives the pack's bytes on disk so far and its total size.
    public func download(
        _ pack: ModelPack,
        progress: @escaping @Sendable (_ done: Int64, _ total: Int64) -> Void = { _, _ in }
    ) async throws {
        try prepareDirectory()
        let pending = pack.files.filter { !isVerified($0) }
        let needed = pending.reduce(0) { $0 + $1.size - min(partialSize(of: $1), $1.size) }
        let available = try availableSpace(directory)
        guard needed + Self.spaceMargin <= available else {
            throw ModelStoreError.notEnoughSpace(needed: needed + Self.spaceMargin, available: available)
        }

        var finished = pack.files.filter(isVerified).reduce(0) { $0 + $1.size }
        for file in pending {
            let before = finished
            try await fetch(file) { onDisk in progress(before + onDisk, pack.totalSize) }
            try verify(file)
            finished += file.size
            progress(finished, pack.totalSize)
        }
    }

    /// Removes the pack's files, partial downloads and markers.
    public func delete(_ pack: ModelPack) throws {
        for file in pack.files {
            for url in [location(of: file), partURL(of: file), markerURL(of: file)]
            where FileManager.default.fileExists(atPath: url.path) {
                try FileManager.default.removeItem(at: url)
            }
        }
    }

    /// The space left for important data on the volume holding `url`.
    public static let volumeAvailableSpace: @Sendable (URL) throws -> Int64 = { url in
        let values = try url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values.volumeAvailableCapacityForImportantUsage ?? 0
    }

    private func fetch(_ file: ModelFile, progress: @escaping @Sendable (Int64) -> Void) async throws {
        let part = partURL(of: file)
        var offset = partialSize(of: file)
        if offset > file.size {
            try FileManager.default.removeItem(at: part)
            offset = 0
        }
        if offset < file.size {
            try await FileDownload.run(from: file.url, appendingTo: part, offset: offset, session: session, progress: progress)
        }
        let destination = location(of: file)
        if FileManager.default.fileExists(atPath: destination.path) {
            try FileManager.default.removeItem(at: destination)
        }
        try FileManager.default.moveItem(at: part, to: destination)
    }

    /// Checks size and hash. A file that fails is deleted, so the next attempt starts clean.
    private func verify(_ file: ModelFile) throws {
        let url = location(of: file)
        let size = Self.size(of: url) ?? 0
        guard size == file.size else {
            try? FileManager.default.removeItem(at: url)
            throw ModelStoreError.wrongSize(file: file.name, expected: file.size, actual: size)
        }
        guard try Self.sha256(of: url) == file.sha256 else {
            try? FileManager.default.removeItem(at: url)
            throw ModelStoreError.wrongHash(file: file.name)
        }
        try Data(file.sha256.utf8).write(to: markerURL(of: file), options: .atomic)
    }

    private func isVerified(_ file: ModelFile) -> Bool {
        Self.size(of: location(of: file)) == file.size
            && (try? String(contentsOf: markerURL(of: file), encoding: .utf8)) == file.sha256
    }

    private func prepareDirectory() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var url = directory
        try url.setResourceValues(values)
    }

    private func partialSize(of file: ModelFile) -> Int64 {
        Self.size(of: partURL(of: file)) ?? 0
    }

    private func partURL(of file: ModelFile) -> URL {
        directory.appendingPathComponent(file.name + ".part")
    }

    private func markerURL(of file: ModelFile) -> URL {
        directory.appendingPathComponent(file.name + ".sha256")
    }

    /// Nil when there's no file.
    private static func size(of url: URL) -> Int64? {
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

/// One HTTP request whose body is appended to a file as it arrives.
final class FileDownload: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let handle: FileHandle
    private let progress: @Sendable (Int64) -> Void
    private let lock = NSLock()
    private var onDisk: Int64  // guarded by lock
    private var failure: (any Error)?  // guarded by lock
    private var continuation: CheckedContinuation<Void, any Error>?  // guarded by lock

    private init(handle: FileHandle, onDisk: Int64, progress: @escaping @Sendable (Int64) -> Void) {
        self.handle = handle
        self.onDisk = onDisk
        self.progress = progress
    }

    /// Requests `url` from byte `offset` and appends the body to `part`. A server
    /// that ignores the range sends the whole file, and the part starts over.
    static func run(
        from url: URL,
        appendingTo part: URL,
        offset: Int64,
        session: URLSession,
        progress: @escaping @Sendable (Int64) -> Void
    ) async throws {
        if !FileManager.default.fileExists(atPath: part.path) {
            FileManager.default.createFile(atPath: part.path, contents: nil)
        }
        let handle = try FileHandle(forWritingTo: part)
        defer { try? handle.close() }
        try handle.seek(toOffset: UInt64(offset))

        var request = URLRequest(url: url)
        if offset > 0 {
            request.setValue("bytes=\(offset)-", forHTTPHeaderField: "Range")
        }
        let download = FileDownload(handle: handle, onDisk: offset, progress: progress)
        let task = session.dataTask(with: request)
        task.delegate = download
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                download.lock.withLock { download.continuation = continuation }
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        switch status {
        case 206:
            completionHandler(.allow)
        case 200:
            do {
                try handle.truncate(atOffset: 0)
                lock.withLock { onDisk = 0 }
                completionHandler(.allow)
            } catch {
                lock.withLock { failure = error }
                completionHandler(.cancel)
            }
        default:
            lock.withLock { failure = ModelStoreError.badStatus(status) }
            completionHandler(.cancel)
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        do {
            try handle.write(contentsOf: data)
            progress(lock.withLock {
                onDisk += Int64(data.count)
                return onDisk
            })
        } catch {
            lock.withLock { failure = error }
            dataTask.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        let (continuation, failure) = lock.withLock {
            defer { self.continuation = nil }
            return (self.continuation, self.failure ?? error)
        }
        if let failure {
            continuation?.resume(throwing: failure)
        } else {
            continuation?.resume()
        }
    }
}
