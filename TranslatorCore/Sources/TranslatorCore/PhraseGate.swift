import Foundation

/// Whether a phrase stands. One submitted early, while the speaker may still go on, is
/// undecided until the session commits or withdraws it: stage 1 runs the model meanwhile and
/// holds back whatever would be shown, spoken or remembered. One submitted as finished stands
/// from the start.
final class PhraseGate: @unchecked Sendable {
    enum Decision: Sendable {
        case pending, committed, withdrawn
    }

    // What makes `@unchecked Sendable` safe: the three below are only touched under `lock`.
    private let lock = NSLock()
    private var current: Decision
    private var waiters: [CheckedContinuation<Bool, Never>] = []
    private var held: [@Sendable () -> Void] = []

    init(committed: Bool) {
        current = committed ? .committed : .pending
    }

    var decision: Decision {
        lock.withLock { current }
    }

    /// The phrase stands: what was held runs now.
    func commit() {
        decide(.committed)
    }

    /// The phrase doesn't stand: what was held is dropped.
    func withdraw() {
        decide(.withdrawn)
    }

    /// Runs `action` once the phrase stands: now, at `commit()`, or never.
    func whenCommitted(_ action: @escaping @Sendable () -> Void) {
        let runsNow: Bool = lock.withLock {
            switch current {
            case .committed:
                return true
            case .pending:
                held.append(action)
                return false
            case .withdrawn:
                return false
            }
        }
        if runsNow { action() }
    }

    /// Waits for the decision: true once the phrase stands, false once it's withdrawn. A
    /// cancelled wait withdraws it.
    func decided() async -> Bool {
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let decision: Decision = lock.withLock {
                    if current == .pending { waiters.append(continuation) }
                    return current
                }
                if decision != .pending {
                    continuation.resume(returning: decision == .committed)
                }
            }
        } onCancel: {
            withdraw()
        }
    }

    private func decide(_ decision: Decision) {
        let (waiting, actions): ([CheckedContinuation<Bool, Never>], [@Sendable () -> Void]) = lock.withLock {
            guard current == .pending else { return ([], []) }
            current = decision
            defer {
                waiters = []
                held = []
            }
            return (waiters, decision == .committed ? held : [])
        }
        actions.forEach { $0() }
        waiting.forEach { $0.resume(returning: decision == .committed) }
    }
}
