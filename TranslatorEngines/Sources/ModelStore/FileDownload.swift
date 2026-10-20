import Foundation

/// One HTTP request whose body is appended to a file as it arrives.
final class FileDownload: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let handle: FileHandle
    private let progress: @Sendable (Int64) -> Void
    private let lock = NSLock()
    private var onDisk: Int64  // guarded by lock
    private var failure: (any Error)?  // guarded by lock
    private var continuation: CheckedContinuation<Void, any Error>?  // guarded by lock
    /// How the task ended, when that happened before anyone waited for it.
    private var outcome: Result<Void, any Error>?  // guarded by lock

    private init(handle: FileHandle, onDisk: Int64, progress: @escaping @Sendable (Int64) -> Void) {
        self.handle = handle
        self.onDisk = onDisk
        self.progress = progress
    }

    /// Requests `url` from byte `offset` and appends the body to `part`. A server
    /// that ignores the range sends the whole file, and the part starts over.
    ///
    /// `progress` gets the bytes in `part` after each write, on URLSession's
    /// delegate queue. Cancelling the task cancels the request and throws
    /// `CancellationError`.
    static func run(
        from url: URL,
        appendingTo part: URL,
        offset: Int64,
        session: URLSession,
        progress: @escaping @Sendable (Int64) -> Void
    ) async throws {
        try Task.checkCancellation()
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
                if download.wait(with: continuation) {
                    task.resume()
                }
            }
        } onCancel: {
            task.cancel()
        }
    }

    /// Keeps the continuation for when the task ends, and says whether to start the
    /// task. If it already ended, which URLSession does to a task cancelled before
    /// `resume()`, the continuation is resumed at once instead.
    private func wait(with continuation: CheckedContinuation<Void, any Error>) -> Bool {
        let ended: Result<Void, any Error>? = lock.withLock {
            if outcome == nil { self.continuation = continuation }
            return outcome
        }
        guard let ended else { return true }
        continuation.resume(with: ended)
        return false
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
        let (continuation, outcome) = lock.withLock {
            let outcome = Self.outcome(failure: failure, error: error)
            defer { self.continuation = nil }
            if self.continuation == nil { self.outcome = outcome }
            return (self.continuation, outcome)
        }
        continuation?.resume(with: outcome)
    }

    /// Our own failure comes first. URLSession's cancel is the task's cancellation,
    /// so it becomes `CancellationError`.
    private static func outcome(failure: (any Error)?, error: (any Error)?) -> Result<Void, any Error> {
        if let failure { return .failure(failure) }
        if let error = error as? URLError, error.code == .cancelled { return .failure(CancellationError()) }
        if let error { return .failure(error) }
        return .success(())
    }
}
