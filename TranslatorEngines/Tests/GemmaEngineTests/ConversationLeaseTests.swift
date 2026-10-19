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

    @Test func releaseFreesTheObjectWhenNothingElseHoldsIt() async {
        let log = Log()
        let lease = ConversationLease(Tracked { log.append("freed") }, cancel: { _ in })
        await lease.release()
        log.append("released")
        #expect(log.entries == ["freed", "released"])
    }

    @Test func releaseWaitsForTheOtherOwnerAndFreesTheObjectItself() async {
        let log = Log()
        var object: Tracked? = Tracked { log.append("freed") }
        let lease = ConversationLease(object!, cancel: { _ in })
        // Stands in for LiteRT-LM's stream callback, which lets go of its reference late.
        let callback = Holder(object!)
        object = nil
        Task.detached {
            try? await Task.sleep(for: .milliseconds(50))
            log.append("callback let go")
            callback.drop()
        }
        await lease.release()
        log.append("released")
        // Freed inside release(), after the callback let go: never on the callback's side.
        #expect(log.entries == ["callback let go", "freed", "released"])
    }
}

private final class Tracked: Sendable {
    private let onDeinit: @Sendable () -> Void

    init(onDeinit: @escaping @Sendable () -> Void = {}) {
        self.onDeinit = onDeinit
    }

    deinit { onDeinit() }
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
