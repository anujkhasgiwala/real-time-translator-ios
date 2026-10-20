import Foundation

/// Passes one transfer's progress, the bytes of the file on disk, to the callers
/// waiting for it. A caller that joins late gets the latest report at once.
final class TransferProgress: @unchecked Sendable {
    private let lock = NSLock()
    private var observers: [UUID: @Sendable (Int64) -> Void] = [:]  // guarded by lock
    private var latest: Int64?  // guarded by lock

    func add(_ id: UUID, _ observer: @escaping @Sendable (Int64) -> Void) {
        lock.withLock {
            observers[id] = observer
            if let latest { observer(latest) }
        }
    }

    /// Once this returns, the observer gets no more reports.
    func remove(_ id: UUID) {
        lock.withLock { observers[id] = nil }
    }

    /// Reports under the lock, so reports never overlap or arrive out of order.
    func send(_ onDisk: Int64) {
        lock.withLock {
            latest = onDisk
            for observer in observers.values {
                observer(onDisk)
            }
        }
    }
}
