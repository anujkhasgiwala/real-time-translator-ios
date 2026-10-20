import Foundation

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
