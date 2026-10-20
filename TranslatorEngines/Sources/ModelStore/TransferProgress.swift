import Foundation

/// Passes one transfer's events to the callers waiting for it. A caller that joins
/// late gets the latest event at once.
final class TransferProgress: @unchecked Sendable {
    private let lock = NSLock()
    private var observers: [UUID: @Sendable (TransferEvent) -> Void] = [:]  // guarded by lock
    private var latest: TransferEvent?  // guarded by lock

    func add(_ id: UUID, _ observer: @escaping @Sendable (TransferEvent) -> Void) {
        lock.withLock {
            observers[id] = observer
            if let latest { observer(latest) }
        }
    }

    /// Once this returns, the observer gets no more events.
    func remove(_ id: UUID) {
        lock.withLock { observers[id] = nil }
    }

    /// Sends under the lock, so events never overlap or arrive out of order.
    func send(_ event: TransferEvent) {
        lock.withLock {
            latest = event
            for observer in observers.values {
                observer(event)
            }
        }
    }
}
