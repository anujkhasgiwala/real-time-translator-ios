import Foundation
import Testing
@testable import GemmaEngine

@Suite struct ConversationLeaseTests {
    @Test func startHandsTheObjectToTheBody() throws {
        let object = Tracked()
        let lease = ConversationLease(object, cancel: { _ in })
        #expect(try lease.start { $0 } === object)
    }

    @Test func startRefusesOnceCancelled() {
        let cancels = Log()
        let lease = ConversationLease(Tracked(), cancel: { _ in cancels.append("cancel") })
        lease.cancel()
        #expect(throws: CancellationError.self) {
            try lease.start { _ in Issue.record("started after a cancel") }
        }
        #expect(cancels.entries == ["cancel"])
    }

    @Test func aCancelThatLandsWhileStartingIsSentAgainAfterward() throws {
        let cancels = Log()
        let lease = ConversationLease(Tracked(), cancel: { _ in cancels.append("cancel") })
        // The first cancel finds nothing to stop yet; start re-sends it once generation exists.
        try lease.start { _ in lease.cancel() }
        #expect(cancels.entries == ["cancel", "cancel"])
    }

    @Test func aCancelIsSentAgainWhenTextStillArrivesAfterIt() {
        let cancels = Log()
        let lease = ConversationLease(Tracked(), cancel: { _ in cancels.append("cancel") })
        #expect(!lease.resendCancelIfNeeded())
        lease.cancel()
        // Decode starts with a fresh cancel flag, so the first cancel can be lost.
        #expect(lease.resendCancelIfNeeded())
        #expect(cancels.entries == ["cancel", "cancel"])
    }

    @Test func releaseFreesTheObjectWhenNothingElseHoldsIt() async {
        let log = Log()
        let lease = ConversationLease(Tracked { log.append("freed by \(FreedBy.side)") }, cancel: { _ in })
        await FreedBy.$side.withValue("release()") { await lease.release() }
        log.append("released")
        #expect(log.entries == ["freed by release()", "released"])
    }

    @Test func releaseWaitsForTheOtherOwnerAndFreesTheObjectItself() async {
        let log = Log()
        let (lease, callback) = sharedLease(log)
        Task.detached {
            try? await Task.sleep(for: .milliseconds(50))
            log.append("callback let go")
            callback.drop()
        }
        await FreedBy.$side.withValue("release()") { await lease.release() }
        log.append("released")
        // Freed inside release(), after the callback let go: never on the callback's side.
        #expect(log.entries == ["callback let go", "freed by release()", "released"])
    }

    @Test func releaseWaitsEvenInACancelledTask() async {
        let log = Log()
        let (lease, callback) = sharedLease(log)
        Task.detached {
            try? await Task.sleep(for: .milliseconds(50))
            log.append("callback let go")
            callback.drop()
        }
        let releasing = Task {
            // As a reader moved into a task group could be.
            withUnsafeCurrentTask { $0?.cancel() }
            await FreedBy.$side.withValue("release()") { await lease.release() }
        }
        await releasing.value
        #expect(log.entries == ["callback let go", "freed by release()"])
    }

    @Test func theObjectIsFreedOutsideTheLock() async {
        let log = Log()
        let box = LeaseBox()
        // The teardown calls back into the lease, which would deadlock under the lock.
        let lease = ConversationLease(Tracked { box.lease?.cancel(); log.append("freed") }, cancel: { _ in })
        box.lease = lease
        Task.detached { await lease.release() }
        // Generous, since other suites can pause the process at launch; a deadlock never resolves.
        let deadline = ContinuousClock.now + .seconds(10)
        while log.entries.isEmpty, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(5))
        }
        #expect(log.entries == ["freed"])
    }

    @Test func releaseGivesUpAfterItsTimeout() async {
        let log = Log()
        let (lease, callback) = sharedLease(log)
        let start = ContinuousClock.now
        await FreedBy.$side.withValue("release()") { await lease.release(timeout: .milliseconds(100)) }
        #expect(start.duration(to: .now) >= .milliseconds(100))
        #expect(log.entries.isEmpty)
        callback.drop()
        #expect(log.entries == ["freed by the other owner"])
    }
}

/// Which side dropped the last reference, read when the object is freed.
private enum FreedBy {
    @TaskLocal static var side = "the other owner"
}

/// A lease whose object is also held by a stand-in for LiteRT-LM's stream callback,
/// which lets go of its reference late.
private func sharedLease(_ log: Log) -> (ConversationLease<Tracked>, Holder) {
    let object = Tracked { log.append("freed by \(FreedBy.side)") }
    return (ConversationLease(object, cancel: { _ in }), Holder(object))
}

private final class Tracked: Sendable {
    private let onDeinit: @Sendable () -> Void

    init(onDeinit: @escaping @Sendable () -> Void = {}) {
        self.onDeinit = onDeinit
    }

    deinit { onDeinit() }
}

private final class LeaseBox: @unchecked Sendable {
    var lease: ConversationLease<Tracked>?
}

private final class Holder: @unchecked Sendable {
    private let lock = NSLock()
    private var object: Tracked?

    init(_ object: Tracked) {
        self.object = object
    }

    func drop() {
        lock.withLock { object = nil }
    }
}

private final class Log: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [String] = []

    func append(_ entry: String) {
        lock.withLock { recorded.append(entry) }
    }

    var entries: [String] { lock.withLock { recorded } }
}
