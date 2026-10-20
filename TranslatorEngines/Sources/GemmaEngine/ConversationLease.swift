import Foundation
import os

/// Holds our only reference to one phrase's LiteRT-LM conversation, and frees it
/// safely. Generic so the rules can be tested without the model.
///
/// It works around three things LiteRT-LM 0.18.0 does:
/// - **Freeing on the wrong thread stalls the engine.** The stream's final callback
///   releases its own reference to the conversation. If that is the last one, the
///   conversation is destroyed on LiteRT-LM's callback thread. Its destructor then
///   waits for that same thread, and the whole engine stalls for 10 minutes.
///   `release()` therefore frees the conversation here, once the callback has let go.
/// - **An early cancel finds nothing to stop.** A cancel that lands before the
///   message is queued does nothing. `start` refuses to begin after a cancel, and
///   re-sends a cancel that arrived while it was starting.
/// - **A cancel between prefill and decode is lost.** Decode starts with a fresh
///   cancel flag, so `resendCancelIfNeeded()` sends the cancel again whenever text
///   still arrives after one.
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

    /// Whether the lease was cancelled. If it was, the cancel is sent again, in case
    /// LiteRT-LM lost it between prefill and decode.
    func resendCancelIfNeeded() -> Bool {
        let (cancelled, object) = lock.withLock { (isCancelled, isCancelled ? self.object : nil) }
        if let object {
            sendCancel(object)
        }
        return cancelled
    }

    /// Frees the object on this task once every other reference is gone. Call it
    /// after the stream has ended. It waits even in a cancelled task, because letting
    /// go early is what stalls the engine.
    func release(timeout: Duration = .seconds(5)) async {
        let deadline = ContinuousClock.now + timeout
        while true {
            if freeIfUnique() { return }
            guard ContinuousClock.now < deadline else { break }
            // Not Task.sleep, which returns at once in a cancelled task.
            await withCheckedContinuation { continuation in
                DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(1)) { continuation.resume() }
            }
        }
        // Still shared, which shouldn't happen. The other owner frees it; if that's
        // LiteRT-LM's callback, the engine stalls.
        Logger(subsystem: "TranslatorEngines", category: "GemmaEngine")
            .fault("A conversation was still shared when its release timed out")
        let dropped = lock.withLock { () -> Object? in
            defer { object = nil }
            return object
        }
        // Freed here, after the unlock. A discarded `_ =` result would let the optimizer
        // free it inside the lock instead.
        withExtendedLifetime(dropped) {}
    }

    /// Frees the object if nothing else holds it, and says whether it did. It's taken
    /// out under the lock but freed after it, since the native teardown takes a while.
    private func freeIfUnique() -> Bool {
        let taken: Object?? = lock.withLock {
            guard object == nil || isKnownUniquelyReferenced(&object) else { return nil }
            defer { object = nil }
            return .some(object)
        }
        return withExtendedLifetime(taken) { taken != nil }  // freed after the unlock, even at -O
    }
}
