import SwiftUI
import TranslatorCore

/// A running session: the direction, the visualizer, the transcript, the status and the
/// controls. When the session ends on its own, it stays on screen with the reason.
struct TranslatorView: View {
    @Environment(AppModel.self) private var model
    let session: TranslatorSession

    var body: some View {
        VStack(spacing: 0) {
            header
            banners
            PulseVisualizer(mode: visualizerMode, level: { session.level })
                .frame(height: 150)
                .contentShape(Rectangle())
                .onTapGesture { session.togglePause() }
                .accessibilityAddTraits(.isButton)
                .accessibilityLabel(session.pauseReason == nil ? "Pause" : "Resume")
            transcript
            statusLine
            controls
        }
    }

    // MARK: Parts

    private var header: some View {
        HStack(spacing: 10) {
            Circle()
                .fill(liveColor)
                .frame(width: 10, height: 10)
            Text("\(session.direction.source.rawValue) → \(session.direction.target.rawValue)")
                .font(.headline)
            Spacer()
        }
        .padding(.horizontal)
        .padding(.vertical, 12)
    }

    @ViewBuilder
    private var banners: some View {
        VStack(spacing: 6) {
            if session.isHot {
                Banner(text: "Phone is hot, translations may slow down", systemImage: "thermometer.high", tint: .orange)
            }
            if session.board.showsFailure && session.isRunning {
                Banner(text: "Translation failed", systemImage: "exclamationmark.triangle.fill", tint: .red)
            }
            if let error = session.resumeError {
                Banner(text: "Couldn't resume: \(error)", systemImage: "speaker.slash.fill", tint: .red)
            }
        }
        .padding(.horizontal)
    }

    private var transcript: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16) {
                    if session.board.rows.isEmpty && session.isRunning {
                        Text("Speak \(session.direction.source.rawValue), then pause. The translation appears here and is spoken in \(session.direction.target.rawValue).")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    ForEach(session.board.rows) { row in
                        TranscriptRowView(row: row, audioSeconds: session.firstAudioSeconds[row.id])
                            .id(row.id)
                    }
                }
                .padding()
            }
            .onChange(of: session.board.rows.count) { scrollToBottom(proxy) }
            .onChange(of: session.firstAudioSeconds.count) { scrollToBottom(proxy) }
        }
    }

    private var statusLine: some View {
        HStack(spacing: 8) {
            if session.status == .translating {
                ProgressView()
                    .controlSize(.small)
            }
            Text(statusText)
                .font(.callout.weight(.medium))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
    }

    @ViewBuilder
    private var controls: some View {
        if session.isRunning {
            HStack(spacing: 44) {
                ControlButton(
                    title: session.isMicOn ? "Mic" : "Mic off",
                    systemImage: session.isMicOn ? "mic.fill" : "mic.slash.fill",
                    tint: session.isMicOn ? .accentColor : .secondary
                ) { session.toggleMic() }
                ControlButton(
                    title: session.pauseReason == nil ? "Pause" : "Resume",
                    systemImage: session.pauseReason == nil ? "pause.fill" : "play.fill",
                    tint: .accentColor
                ) { session.togglePause() }
                ControlButton(title: "Stop", systemImage: "stop.fill", tint: .red) {
                    Task { await model.closeSession() }
                }
            }
            .padding()
        } else {
            VStack(spacing: 12) {
                Text(session.endMessage ?? session.board.fatalMessage ?? "The session ended.")
                    .multilineTextAlignment(.center)
                Button("Done") {
                    Task { await model.closeSession() }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
            }
            .padding()
        }
    }

    // MARK: State

    private var liveColor: Color {
        guard session.isRunning else { return .secondary }
        return session.pauseReason == nil ? .green : .orange
    }

    private var visualizerMode: PulseVisualizer.Mode {
        switch session.status {
        case .listening: .listening
        case .speaking: .speaking
        case .translating, .micOff, .stopped: .idle
        case .paused: .paused
        }
    }

    private var statusText: String {
        switch session.status {
        case .listening: "Listening"
        case .translating: "Translating"
        case .speaking: "Speaking"
        case .paused: session.pauseReason == .user ? "Paused" : "Paused, tap to resume"
        case .micOff: "Mic off"
        case .stopped: "Stopped"
        }
    }

    private func scrollToBottom(_ proxy: ScrollViewProxy) {
        guard let last = session.board.rows.last else { return }
        withAnimation {
            proxy.scrollTo(last.id, anchor: .bottom)
        }
    }
}

/// One phrase: what was said, its translation under it, and how long they took.
private struct TranscriptRowView: View {
    let row: TranscriptBoard.Row
    /// From submit to the first spoken sentence, once it's known.
    let audioSeconds: Double?

    var body: some View {
        switch row {
        case .translated(let entry):
            VStack(alignment: .leading, spacing: 4) {
                Text(entry.source)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Text(entry.target)
                    .font(.title3.weight(.medium))
                    // Failed validation: shown and spoken, but not remembered.
                    .opacity(entry.isValid ? 1 : 0.45)
                Text(timings(entry))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.tertiary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .textSelection(.enabled)
        case .unintelligible:
            Text("Couldn't make that out")
                .font(.subheadline)
                .italic()
                .foregroundStyle(.secondary)
        }
    }

    /// "text 1.4 s · audio 2.3 s". Both run from submit, which is about 400 ms after the
    /// speaker stopped.
    private func timings(_ entry: TranscriptEntry) -> String {
        var text = "text \(Format.seconds(entry.modelSeconds))"
        if let audioSeconds {
            text += " · audio \(Format.seconds(audioSeconds))"
        }
        return text
    }
}

private struct Banner: View {
    let text: String
    let systemImage: String
    let tint: Color

    var body: some View {
        Label(text, systemImage: systemImage)
            .font(.footnote.weight(.medium))
            .foregroundStyle(tint)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(10)
            .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
    }
}

private struct ControlButton: View {
    let title: String
    let systemImage: String
    let tint: Color
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(systemName: systemImage)
                    .font(.title2)
                    .frame(width: 56, height: 56)
                    .background(tint.opacity(0.15), in: Circle())
                Text(title)
                    .font(.caption)
            }
            .foregroundStyle(tint)
        }
        .buttonStyle(.plain)
    }
}
