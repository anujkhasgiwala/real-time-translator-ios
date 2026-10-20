import Foundation

/// One HTTP request whose body is appended to a ".part" file as it arrives.
final class FileDownload: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    /// A 206 whose Content-Range doesn't continue the ".part", so the caller has to
    /// start the file over.
    struct MismatchedRange: Error {}

    private let handle: FileHandle
    private let offset: Int64
    private let expectedSize: Int64
    private let progress: @Sendable (Int64) -> Void
    private let lock = NSLock()
    private var onDisk: Int64  // guarded by lock
    /// The body went past `expectedSize`, so the request was stopped.
    private var overran = false  // guarded by lock
    private var failure: (any Error)?  // guarded by lock
    private var continuation: CheckedContinuation<Void, any Error>?  // guarded by lock
    /// How the task ended, when that happened before anyone waited for it.
    private var outcome: Result<Void, any Error>?  // guarded by lock

    private init(handle: FileHandle, offset: Int64, expectedSize: Int64, progress: @escaping @Sendable (Int64) -> Void) {
        self.handle = handle
        self.offset = offset
        self.expectedSize = expectedSize
        self.onDisk = offset
        self.progress = progress
    }

    /// Requests `url` from byte `offset` and appends the body to `part`.
    ///
    /// - A server that ignores the range sends the whole file with a 200, and the
    ///   part starts over.
    /// - A 206 must continue the part: its Content-Range has to start at `offset`,
    ///   for a file of `expectedSize`. Otherwise this throws `MismatchedRange`, or
    ///   `badStatus(206)` for a request that asked for no range at all.
    /// - The request stops once the part is longer than `expectedSize`, and the
    ///   caller finds it too long.
    ///
    /// `progress` gets the bytes in `part` after each write, on URLSession's delegate
    /// queue. Cancelling the task cancels the request and throws `CancellationError`.
    static func run(
        from url: URL,
        appendingTo part: URL,
        offset: Int64,
        expectedSize: Int64,
        session: URLSession,
        progress: @escaping @Sendable (Int64) -> Void
    ) async throws {
        try Task.checkCancellation()
        if !FileManager.default.fileExists(atPath: part.path) {
            FileManager.default.createFile(atPath: part.path, contents: nil)
        }
        let handle = try FileHandle(forWritingTo: part)
        defer { try? handle.close() }
        try handle.truncate(atOffset: UInt64(offset))

        var request = URLRequest(url: url)
        if offset > 0 {
            request.setValue("bytes=\(offset)-", forHTTPHeaderField: "Range")
        }
        let download = FileDownload(handle: handle, offset: offset, expectedSize: expectedSize, progress: progress)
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
        let response = response as? HTTPURLResponse
        switch response?.statusCode ?? 0 {
        case 206:
            let range = response?.value(forHTTPHeaderField: "Content-Range").flatMap(ContentRange.init)
            guard let range, range.start == offset, range.total == expectedSize else {
                fail(offset > 0 ? MismatchedRange() : ModelStoreError.badStatus(206), completionHandler)
                return
            }
            completionHandler(.allow)
        case 200:
            do {
                try handle.truncate(atOffset: 0)
                lock.withLock { onDisk = 0 }
                completionHandler(.allow)
            } catch {
                fail(error, completionHandler)
            }
        case let status:
            fail(ModelStoreError.badStatus(status), completionHandler)
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        // Data can still arrive after the request was stopped; none of it belongs in the part.
        guard lock.withLock({ !overran && failure == nil }) else { return }
        do {
            try handle.write(contentsOf: data)
        } catch {
            lock.withLock { failure = error }
            dataTask.cancel()
            return
        }
        let (bytes, tooLong) = lock.withLock {
            onDisk += Int64(data.count)
            overran = onDisk > expectedSize
            return (onDisk, overran)
        }
        progress(bytes)
        if tooLong {
            dataTask.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        let (continuation, outcome) = lock.withLock {
            let outcome = Self.outcome(failure: failure, overran: overran, error: error)
            defer { self.continuation = nil }
            if self.continuation == nil { self.outcome = outcome }
            return (self.continuation, outcome)
        }
        continuation?.resume(with: outcome)
    }

    private func fail(_ error: any Error, _ completionHandler: (URLSession.ResponseDisposition) -> Void) {
        lock.withLock { failure = error }
        completionHandler(.cancel)
    }

    /// Our own failure comes first. A body that ran too long was stopped on purpose,
    /// and the caller finds the part too long. URLSession's cancel is the task's
    /// cancellation, so it becomes `CancellationError`.
    private static func outcome(failure: (any Error)?, overran: Bool, error: (any Error)?) -> Result<Void, any Error> {
        if let failure { return .failure(failure) }
        if overran { return .success(()) }
        if let error = error as? URLError, error.code == .cancelled { return .failure(CancellationError()) }
        if let error { return .failure(error) }
        return .success(())
    }
}

/// A "bytes <start>-<end>/<total>" Content-Range header, with a known total.
struct ContentRange: Equatable, Sendable {
    let start: Int64
    let end: Int64
    let total: Int64

    init(start: Int64, end: Int64, total: Int64) {
        self.start = start
        self.end = end
        self.total = total
    }

    init?(_ header: String) {
        let unitAndRest = header.split(separator: " ", maxSplits: 1)
        guard unitAndRest.count == 2, unitAndRest[0] == "bytes" else { return nil }
        let rangeAndTotal = unitAndRest[1].split(separator: "/")
        guard rangeAndTotal.count == 2, let total = Int64(rangeAndTotal[1]) else { return nil }
        let bounds = rangeAndTotal[0].split(separator: "-")
        guard bounds.count == 2, let start = Int64(bounds[0]), let end = Int64(bounds[1]),
              start <= end, end < total else { return nil }
        self.init(start: start, end: end, total: total)
    }
}
