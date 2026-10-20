import Foundation

/// How a pack's download is going, for the Setup screen.
public enum DownloadProgress: Sendable, Equatable {
    /// The pack's bytes on disk so far, and its total size. Partial files count, so
    /// a resumed download starts where it left off.
    case downloading(done: Int64, total: Int64)
    /// A downloaded file is being hashed, which takes seconds for gigabytes.
    case verifying(file: String)
}

/// What happens to one file's transfer, as its callers hear it.
enum TransferEvent: Sendable, Equatable {
    /// The bytes of the file on disk.
    case onDisk(Int64)
    case verifying
}

/// Turns the events of a pack's files into one caller's progress reports, and
/// throttles them: a report goes out once 100 ms have passed or the pack has moved
/// by 1% since the last one, and always when a file is complete or verifying
/// starts. Reports go out under a lock, so they never overlap and stay in order.
final class PackProgress: @unchecked Sendable {
    private static let interval = Duration.milliseconds(100)

    private let total: Int64
    private let now: @Sendable () -> ContinuousClock.Instant
    private let report: @Sendable (DownloadProgress) -> Void
    private let lock = NSLock()
    private var bytes: [String: Int64]  // by file name; guarded by lock
    private var last: (done: Int64, time: ContinuousClock.Instant)?  // guarded by lock

    /// - Parameters:
    ///   - bytesOnDisk: what each of the pack's files already has, by name.
    ///   - now: the time, which tests replace.
    init(
        total: Int64,
        bytesOnDisk: [String: Int64],
        now: @escaping @Sendable () -> ContinuousClock.Instant = { .now },
        report: @escaping @Sendable (DownloadProgress) -> Void
    ) {
        self.total = total
        self.bytes = bytesOnDisk
        self.now = now
        self.report = report
    }

    /// Reports where the pack starts, unthrottled.
    func start() {
        lock.withLock { sendDownloading(at: now()) }
    }

    func update(_ file: ModelFile, with event: TransferEvent) {
        lock.withLock {
            switch event {
            case let .onDisk(onDisk):
                bytes[file.name] = min(onDisk, file.size)
                let now = now()
                if onDisk >= file.size || isDue(at: now) {
                    sendDownloading(at: now)
                }
            case .verifying:
                report(.verifying(file: file.name))
            }
        }
    }

    private var done: Int64 { bytes.values.reduce(0, +) }

    private func isDue(at now: ContinuousClock.Instant) -> Bool {
        guard let last else { return true }
        return now - last.time >= Self.interval || abs(done - last.done) >= total / 100
    }

    private func sendDownloading(at now: ContinuousClock.Instant) {
        let done = done
        last = (done, now)
        report(.downloading(done: done, total: total))
    }
}
