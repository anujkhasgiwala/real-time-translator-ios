import Foundation

/// Holds our only reference to one phrase's LiteRT-LM conversation, and frees it
/// safely. Generic so the rules can be tested without the model.
///
/// It works around two things LiteRT-LM 0.18.0 does:
/// - **Freeing on the wrong thread stalls the engine.** The stream's final callback
///   releases its own reference to the conversation. If that is the last one, the
///   conversation is destroyed on LiteRT-LM's callback thread. Its destructor then
///   waits for that same thread, and the whole engine stalls for 10 minutes.
///   `release()` therefore frees the conversation here, once the callback has let go.
/// - **An early cancel finds nothing to stop.** A cancel that lands before the
///   message is queued does nothing. `start` refuses to begin after a cancel, and
///   re-sends a cancel that arrived while it was starting.
final class ConversationLease<Object: AnyObject & Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var object: Object?  // guarded by lock
    private var isCancelled = false  // guarded by lock
    private let sendCancel: @Sendable (Object) -> Void

    init(_ object: Object, cancel: @escaping @Sendable (Object) -> Void) {
        self.object = object
        self.sendCancel = cancel
    }

    /// Runs `body` (which starts generation) unless the lease was cancelled first.
    func start<Result>(_ body: (Object) throws -> Result) throws -> Result {
        let object = try lock.withLock {
            guard !isCancelled, let object else { throw CancellationError() }
            return object
        }
        let result = try body(object)
        if lock.withLock({ isCancelled }) {
            sendCancel(object)
        }
        return result
    }

    func cancel() {
        let object = lock.withLock {
            isCancelled = true
            return self.object
        }
        if let object {
            sendCancel(object)
        }
    }

    /// Frees the object on this task once every other reference is gone. Call it
    /// after the stream has ended.
    func release() async {
        for _ in 0..<5_000 {
            let released = lock.withLock {
                guard object == nil || isKnownUniquelyReferenced(&object) else { return false }
                object = nil
                return true
            }
            if released { return }
            try? await Task.sleep(for: .milliseconds(1))
        }
        // Still shared after 5 s, which shouldn't happen. Let the other owner free it.
        lock.withLock { object = nil }
    }
}
