import FixtureEval
import SwiftUI

/// The bundled recordings through the real engines: each result as it finishes, the
/// summary, memory, and the saved files to share.
struct DiagnosticsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let runner = model.diagnostics
        List {
            Section {
                controls
            } footer: {
                Text("Runs the \(Self.fixtureCount) bundled recordings through Gemma and Supertonic, one at a time, as engine-eval does on the Mac. It takes several minutes; keep Translator open.")
            }
            Section("Memory") {
                MemoryRow()
            }
            if let engines = model.engines {
                Section("Engines") {
                    LabeledContent("Model", value: engines.modelName)
                    LabeledContent("Model load", value: Format.seconds(engines.modelLoadSeconds))
                    LabeledContent("Voice load", value: Format.seconds(engines.voiceLoadSeconds))
                }
            }
            if !runner.results.isEmpty {
                Section("Results") {
                    ForEach(runner.results, id: \.id) { result in
                        ResultRow(result: result)
                    }
                }
            }
            if !runner.summary.isEmpty {
                Section("Summary") {
                    ScrollView(.horizontal) {
                        Text(runner.summary.joined(separator: "\n"))
                            .font(.system(size: 10, design: .monospaced))
                            .fixedSize()
                            .textSelection(.enabled)
                    }
                }
            }
            if !runner.files.isEmpty {
                Section {
                    ForEach(runner.files, id: \.self) { file in
                        Text(file.lastPathComponent)
                            .font(.footnote.monospaced())
                    }
                    ShareLink(items: runner.files) {
                        Label("Share", systemImage: "square.and.arrow.up")
                    }
                } header: {
                    Text("Saved")
                } footer: {
                    Text("In Translator's Documents folder: the Files app, On My iPhone → Translator. diagnostics-latest.json and .txt hold the last run too.")
                }
            }
        }
        .navigationTitle("Diagnostics")
    }

    private static let fixtureCount = Bundle.main.url(forResource: "Fixtures", withExtension: nil)
        .flatMap { try? Fixture.all(in: $0).count } ?? 50

    @ViewBuilder
    private var controls: some View {
        let runner = model.diagnostics
        switch runner.state {
        case .running(let done, let total):
            ProgressView(value: Double(done), total: Double(max(total, 1))) {
                Text(total == 0 ? "Starting…" : "Running \(min(done + 1, total)) of \(total)")
            }
            Button("Stop", role: .destructive) { runner.stop() }
        case .idle, .finished, .stopped, .failed:
            Button("Run All") { model.runDiagnostics() }
                .disabled(model.engines == nil || model.session != nil)
            switch runner.state {
            case .finished:
                Text("Finished \(runner.results.count) recordings.")
                    .foregroundStyle(.secondary)
            case .stopped:
                Text("Stopped after \(runner.results.count) recordings.")
                    .foregroundStyle(.secondary)
            case .failed(let message):
                Text(message)
                    .foregroundStyle(.red)
            case .idle, .running:
                EmptyView()
            }
        }
    }
}

/// The footprint, its peak and what's left, refreshed every second.
private struct MemoryRow: View {
    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            let memory = MemoryReport.current()
            VStack(alignment: .leading, spacing: 6) {
                LabeledContent("Footprint", value: Format.bytes(Int64(memory.footprint)))
                LabeledContent("Peak", value: Format.bytes(Int64(memory.peak)))
                if let available = memory.available {
                    LabeledContent("Available", value: Format.bytes(Int64(available)))
                }
            }
        }
    }
}

/// One fixture: its status and timings, and what was heard and said.
private struct ResultRow: View {
    let result: FixtureResult

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text(result.id)
                    .font(.caption.monospaced().bold())
                Text(result.status.rawValue)
                    .font(.caption)
                    .foregroundStyle(result.status == .ok ? Color.green : Color.orange)
                if result.numbersRight == false {
                    Text("number lost")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
                Spacer()
            }
            if result.hasTranscript {
                Text(result.heard ?? "")
                    .font(.footnote)
                Text(result.translation ?? "")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            if let detail = result.detail {
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
            }
            Text(timings)
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.tertiary)
        }
    }

    /// Gemma's first token and total, the voice per sentence, and the first audio.
    private var timings: String {
        var parts: [String] = []
        if let seconds = result.firstTokenSeconds {
            parts.append("first token \(Format.seconds(seconds))")
        }
        if let seconds = result.modelSeconds {
            parts.append("text \(Format.seconds(seconds))")
        }
        if let sentences = result.synthesisSeconds, !sentences.isEmpty {
            parts.append("voice " + sentences.map { String(format: "%.1f", $0) }.joined(separator: ", ") + " s")
        }
        if let seconds = result.firstAudioSeconds {
            parts.append("audio \(Format.seconds(seconds))")
        }
        return parts.joined(separator: " · ")
    }
}
