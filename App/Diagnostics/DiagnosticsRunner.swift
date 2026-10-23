import FixtureEval
import Foundation
import Observation
import TranslatorCore

/// Runs the bundled fixtures through the loaded engines, one at a time and waiting for
/// the speech, as engine-eval does on the Mac, so the two compare directly. It writes a
/// `RunRecord` and a text report to Documents.
///
/// Never during a session: Start is off while it runs, and it's reached only from Start.
@MainActor @Observable
final class DiagnosticsRunner {
    enum State: Equatable {
        case idle
        case running(done: Int, total: Int)
        case finished
        case stopped
        case failed(String)
    }

    private(set) var state = State.idle
    private(set) var results: [FixtureResult] = []
    /// `summary(of:)`'s lines for the results.
    private(set) var summary: [String] = []
    /// The last run's record and report, in Documents.
    private(set) var files: [URL] = []
    @ObservationIgnored private var task: Task<Void, Never>?

    var isRunning: Bool {
        if case .running = state { true } else { false }
    }

    /// Runs every fixture in `fixtures`, the bundle's Fixtures folder.
    func run(engines: Engines, fixtures: URL?) {
        guard !isRunning else { return }
        results = []
        summary = []
        files = []
        guard let fixtures else {
            state = .failed(AppError.missingResource("Fixtures").localizedDescription)
            return
        }
        state = .running(done: 0, total: 0)
        let environment = RunEnvironment.current()
        task = Task {
            await runAll(engines: engines, fixtures: fixtures, environment: environment)
        }
    }

    /// Stops after the fixture in flight, and saves what's done.
    func stop() {
        task?.cancel()
    }

    private func runAll(engines: Engines, fixtures directory: URL, environment: RunEnvironment) async {
        ScreenAwake.hold(.diagnostics)
        defer { ScreenAwake.release(.diagnostics) }
        let fixtures: [Fixture]
        do {
            fixtures = try Fixture.all(in: directory)
        } catch {
            state = .failed(describe(error))
            return
        }
        state = .running(done: 0, total: fixtures.count)
        for fixture in fixtures {
            guard !Task.isCancelled, let result = await Self.evaluate(fixture, in: directory, engines: engines) else { break }
            results.append(result)
            state = .running(done: results.count, total: fixtures.count)
        }
        let wasStopped = Task.isCancelled
        summary = FixtureEval.summary(of: results)
        do {
            files = try save(engines: engines, environment: environment, outOf: fixtures.count)
            state = wasStopped ? .stopped : .finished
        } catch {
            state = .failed("The results couldn't be saved: \(describe(error))")
        }
    }

    /// One fixture through a fresh pipeline, with the production prompt. Events that end
    /// without an outcome, or a recording that can't be read, count as a model error, as
    /// in engine-eval, so one bad fixture doesn't end the run. Nil once the run is stopped.
    private nonisolated static func evaluate(_ fixture: Fixture, in directory: URL, engines: Engines) async -> FixtureResult? {
        let start = ContinuousClock.now
        do {
            return try await FixtureEval.evaluate(
                fixture,
                in: directory,
                model: engines.model,
                voice: engines.voice,
                preserveNumbers: true,
                avoidsSlang: true,
                translationFirst: true,
                waitForSpeech: true
            )
        } catch is CancellationError {
            return nil
        } catch {
            var result = FixtureResult(fixture, status: .modelError)
            result.detail = describe(error)
            result.modelSeconds = start.duration(to: .now).asSeconds
            result.scoreNumber(against: fixture)
            return result
        }
    }

    /// Writes the record and the report, under the run's time and as diagnostics-latest,
    /// a fixed name for `xcrun devicectl device copy from`.
    private func save(engines: Engines, environment: RunEnvironment, outOf total: Int) throws -> [URL] {
        let settings = engines.model.settings
        let record = RunRecord(
            environment: environment,
            model: engines.modelName,
            backend: settings.backend.rawValue,
            activation: settings.activation.rawValue,
            prompt: "everyday+translation-first",
            order: settings.audioFirst ? "audio-first" : "text-first",
            seed: settings.seed,
            voice: "supertonic",
            loadSeconds: engines.modelLoadSeconds,
            voiceLoadSeconds: engines.voiceLoadSeconds,
            results: results
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let json = try encoder.encode(record)

        let memory = MemoryReport.current()
        var report = [
            "Translator Diagnostics",
            "\(environment.date)  \(environment.device)  \(environment.os)",
            "\(engines.modelName)  backend=\(settings.backend.rawValue)  activation=\(settings.activation.rawValue)  "
                + "prompt=everyday+translation-first  voice=supertonic",
            "model load \(Format.seconds(engines.modelLoadSeconds))  voice load \(Format.seconds(engines.voiceLoadSeconds))",
            "memory: \(memory.description)",
            "\(results.count) of \(total) fixtures\(results.count < total ? " (stopped)" : "")",
            "",
        ]
        report += results.map(\.line)
        report += [""] + summary
        let text = Data((report.joined(separator: "\n") + "\n").utf8)

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let stamp = formatter.string(from: Date())
        let documents = URL.documentsDirectory
        let jsonFile = documents.appending(path: "diagnostics-\(stamp).json")
        let textFile = documents.appending(path: "diagnostics-\(stamp).txt")
        try json.write(to: jsonFile, options: .atomic)
        try text.write(to: textFile, options: .atomic)
        try json.write(to: documents.appending(path: "diagnostics-latest.json"), options: .atomic)
        try text.write(to: documents.appending(path: "diagnostics-latest.txt"), options: .atomic)
        return [jsonFile, textFile]
    }
}

/// The app's memory, as iOS counts it against the app's limit.
struct MemoryReport: Equatable {
    /// Now: `task_vm_info.phys_footprint`.
    let footprint: UInt64
    /// The highest footprint since launch: `task_vm_info.ledger_phys_footprint_peak`.
    let peak: UInt64
    /// What's left before iOS ends the app: `os_proc_available_memory()`. The Mac has no
    /// such limit.
    let available: UInt64?

    static func current() -> MemoryReport {
        var available: UInt64?
        #if os(iOS)
        available = UInt64(os_proc_available_memory())
        #endif
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let status = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard status == KERN_SUCCESS else { return MemoryReport(footprint: 0, peak: 0, available: available) }
        return MemoryReport(footprint: info.phys_footprint, peak: UInt64(max(info.ledger_phys_footprint_peak, 0)), available: available)
    }

    var description: String {
        var text = "footprint \(Format.bytes(Int64(footprint))), peak \(Format.bytes(Int64(peak)))"
        if let available {
            text += ", available \(Format.bytes(Int64(available)))"
        }
        return text
    }
}
