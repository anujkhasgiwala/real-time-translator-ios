import Foundation
@testable import TranslatorCore

/// Scripted TranslationModel. `respond(callIndex)` returns the model's whole
/// answer, which is streamed back in 3-character pieces like the svc's FakeLLMClient.
final class FakeModel: TranslationModel, @unchecked Sendable {
    struct Call: Sendable {
        let wav: Data
        let system: String
        let user: String
    }

    private let lock = NSLock()
    private var recordedCalls: [Call] = []
    private var recordedTerminations: [String] = []
    private let respond: @Sendable (Int) async throws -> String

    init(respond: @escaping @Sendable (Int) async throws -> String) {
        self.respond = respond
    }

    convenience init(answers: [String]) {
        self.init { index in answers[min(index, answers.count - 1)] }
    }

    var calls: [Call] { lock.withLock { recordedCalls } }
    /// How each stream ended: "cancelled" or "finished".
    var terminations: [String] { lock.withLock { recordedTerminations } }

    func translate(audioWAV: Data, systemPrompt: String, userPrompt: String) -> AsyncThrowingStream<String, Error> {
        let index = lock.withLock {
            recordedCalls.append(Call(wav: audioWAV, system: systemPrompt, user: userPrompt))
            return recordedCalls.count - 1
        }
        let respond = self.respond
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    var rest = Substring(try await respond(index))
                    while !rest.isEmpty {
                        continuation.yield(String(rest.prefix(3)))
                        rest = rest.dropFirst(3)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { [weak self] reason in
                let name = if case .cancelled = reason { "cancelled" } else { "finished" }
                self?.lock.withLock { self?.recordedTerminations.append(name) }
                task.cancel()
            }
        }
    }
}

/// Scripted SpeechSynthesizer that records the sentences it was asked to speak.
final class FakeVoice: SpeechSynthesizer, @unchecked Sendable {
    private let lock = NSLock()
    private var recordedSentences: [String] = []
    private let behavior: @Sendable (String, Int) async throws -> SynthesizedAudio

    init(behavior: @escaping @Sendable (String, Int) async throws -> SynthesizedAudio = { _, _ in
        SynthesizedAudio(samples: [0], sampleRate: 24_000)
    }) {
        self.behavior = behavior
    }

    var spoken: [String] { lock.withLock { recordedSentences } }

    func synthesize(_ text: String, language: Language) async throws -> SynthesizedAudio {
        let index = lock.withLock {
            recordedSentences.append(text)
            return recordedSentences.count - 1
        }
        return try await behavior(text, index)
    }
}

/// A latch that tests use to hold a fake in the middle of a call.
actor Gate {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        guard !isOpen else { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func open() {
        isOpen = true
        waiters.forEach { $0.resume() }
        waiters.removeAll()
    }
}

struct TimedOut: Error, CustomStringConvertible {
    let events: [PipelineEvent]
    var description: String { "Timed out. Events so far: \(events)" }
}

/// Collects a pipeline's events in the background so tests can wait for a condition.
final class EventRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [PipelineEvent] = []
    private var ended = false
    private var task: Task<Void, Never>?

    init(_ stream: AsyncStream<PipelineEvent>) {
        task = Task { [weak self] in
            for await event in stream {
                self?.lock.withLock { self?.recorded.append(event) }
            }
            self?.lock.withLock { self?.ended = true }
        }
    }

    var events: [PipelineEvent] { lock.withLock { recorded } }
    var hasEnded: Bool { lock.withLock { ended } }

    /// Polls until `condition` holds for the events so far, or throws `TimedOut`.
    @discardableResult
    func wait(
        timeout: Duration = .seconds(2),
        until condition: ([PipelineEvent]) -> Bool
    ) async throws -> [PipelineEvent] {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            let snapshot = events
            if condition(snapshot) { return snapshot }
            try await Task.sleep(for: .milliseconds(5))
        }
        throw TimedOut(events: events)
    }
}

extension PipelineEvent {
    var transcript: TranscriptEntry? {
        if case .transcript(let entry) = self { entry } else { nil }
    }

    var speech: SpeechChunk? {
        if case .speech(let chunk) = self { chunk } else { nil }
    }

    var isModelError: Bool {
        if case .modelError = self { true } else { false }
    }

    var isFatal: Bool {
        if case .fatal = self { true } else { false }
    }

    var isUnintelligible: Bool {
        if case .unintelligible = self { true } else { false }
    }
}
