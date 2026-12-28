import SwiftUI
import TranslatorCore

/// A running session, in the web app's style: the soundscape over the top three
/// quarters, with the status, the theme and the controls on it, and the transcript in
/// the bottom quarter. When the session ends on its own, it stays on screen with the
/// reason.
struct TranslatorView: View {
    @Environment(AppModel.self) private var model
    let session: TranslatorSession
    @State private var editsNames = false

    var body: some View {
        let palette = model.theme.palette
        GeometryReader { geometry in
            VStack(spacing: 0) {
                // Text only: the transcript is what's read, so it gets most of the screen.
                let transcriptShare = session.speaks ? 0.25 : 0.6
                stage(palette)
                    .frame(height: geometry.size.height * (1 - transcriptShare))
                transcript
                    .frame(height: geometry.size.height * transcriptShare)
            }
        }
        .sheet(isPresented: $editsNames) {
            NavigationStack {
                SessionNamesSheet(session: session)
            }
            .presentationDetents([.medium])
        }
        .background(palette.background.ignoresSafeArea())
        .preferredColorScheme(.dark)
    }

    // MARK: The stage

    private func stage(_ palette: SoundscapePalette) -> some View {
        ZStack {
            SoundscapeView(mode: soundscapeMode, palette: palette, level: { session.level })
                .ignoresSafeArea(edges: .top)
            SoundscapeGrid()
                .ignoresSafeArea(edges: .top)
            if session.isRunning, session.pauseReason != nil {
                pausedOverlay
            }
            VStack(spacing: 12) {
                header
                banners
                Spacer(minLength: 0)
                controls
            }
            .padding(.horizontal, 20)
            .padding(.top, 8)
            .padding(.bottom, 16)
        }
        // A tap on the soundscape pauses or resumes, as on the web.
        .contentShape(Rectangle())
        .onTapGesture { session.togglePause() }
        .accessibilityAction(named: session.pauseReason == nil ? "Pause" : "Resume") { session.togglePause() }
    }

    private var header: some View {
        @Bindable var model = model
        return VStack(alignment: .leading, spacing: 14) {
            // Back to Start, which ends the session, as Stop does.
            Button {
                Task { await model.closeSession() }
            } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.85))
                    .frame(width: 44, height: 44)
                    .background(.black.opacity(0.3), in: Circle())
                    .overlay(Circle().stroke(Self.slate200.opacity(0.25), lineWidth: 1))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Back")
            HStack(spacing: 12) {
                StatusDot(isLive: session.isRunning && session.pauseReason == nil)
                VStack(alignment: .leading, spacing: 2) {
                    Text(statusText.uppercased())
                        .font(.system(size: 11, weight: .bold))
                        .tracking(2.2)
                        .foregroundStyle(Self.slate400)
                    Text("\(session.direction.source.rawValue) → \(session.direction.target.rawValue)")
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.9))
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
                Spacer()
                ThemePicker(selection: $model.theme)
            }
        }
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
    }

    /// The web's paused look: the soundscape dimmed, with a play badge.
    private var pausedOverlay: some View {
        ZStack {
            Color.black.opacity(0.4)
                .ignoresSafeArea(edges: .top)
            Image(systemName: "play.fill")
                .font(.system(size: 30))
                .foregroundStyle(.white.opacity(0.8))
                .frame(width: 84, height: 84)
                .background(.white.opacity(0.05), in: Circle())
                .overlay(Circle().stroke(.white.opacity(0.1), lineWidth: 1))
        }
        .allowsHitTesting(false)
    }

    /// The web's control pill: the mic, pause and stop, or Done once the session ended.
    @ViewBuilder
    private var controls: some View {
        Group {
            if session.isRunning {
                HStack(spacing: 12) {
                    Button {
                        session.toggleMic()
                    } label: {
                        Label(session.isMicOn ? "Mute mic" : "Unmute mic", systemImage: session.isMicOn ? "mic.fill" : "mic.slash.fill")
                            .font(.system(size: 17, weight: .semibold))
                            .frame(maxWidth: .infinity)
                            .frame(height: 56)
                    }
                    .buttonStyle(PillButtonStyle(tint: session.isMicOn ? Self.red : nil))
                    Button {
                        session.togglePause()
                    } label: {
                        Image(systemName: session.pauseReason == nil ? "pause.fill" : "play.fill")
                            .font(.system(size: 20, weight: .semibold))
                            .frame(width: 56, height: 56)
                    }
                    .buttonStyle(PillButtonStyle(tint: session.pauseReason == nil ? nil : Self.green))
                    .accessibilityLabel(session.pauseReason == nil ? "Pause" : "Resume")
                    Button {
                        editsNames = true
                    } label: {
                        Image(systemName: "person.text.rectangle")
                            .font(.system(size: 20, weight: .semibold))
                            .frame(width: 56, height: 56)
                    }
                    .buttonStyle(PillButtonStyle(tint: nil))
                    .accessibilityLabel("Names")
                    Button {
                        Task { await model.closeSession() }
                    } label: {
                        Image(systemName: "stop.fill")
                            .font(.system(size: 20, weight: .semibold))
                            .frame(width: 56, height: 56)
                    }
                    .buttonStyle(PillButtonStyle(tint: Self.red))
                    .accessibilityLabel("Stop")
                }
            } else {
                VStack(spacing: 12) {
                    Text(session.endMessage ?? session.board.fatalMessage ?? "The session ended.")
                        .font(.callout)
                        .foregroundStyle(.white.opacity(0.85))
                        .multilineTextAlignment(.center)
                    Button {
                        Task { await model.closeSession() }
                    } label: {
                        Text("Done")
                            .font(.system(size: 17, weight: .semibold))
                            .frame(maxWidth: .infinity)
                            .frame(height: 52)
                    }
                    .buttonStyle(PillButtonStyle(tint: nil))
                }
            }
        }
        .padding(14)
        .background(.black.opacity(0.5), in: RoundedRectangle(cornerRadius: 28, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 28, style: .continuous).stroke(Self.slate200.opacity(0.55), lineWidth: 1))
    }

    // MARK: The transcript

    private var transcript: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    if session.board.rows.isEmpty && session.isRunning {
                        Text("Speak \(session.direction.source.rawValue), then pause. The translation appears here"
                            + (session.speaks ? " and is spoken in \(session.direction.target.rawValue)." : "."))
                            .font(.callout)
                            .foregroundStyle(Self.slate400)
                    }
                    ForEach(session.board.rows) { row in
                        TranscriptRowView(row: row, audioSeconds: session.firstAudioSeconds[row.id], large: !session.speaks)
                            .id(row.id)
                    }
                    // Translations shown before their transcript is written.
                    ForEach(session.board.earlyTranslations.sorted { $0.key < $1.key }, id: \.key) { early in
                        Text(early.value)
                            .font(session.speaks ? .title3.weight(.medium) : .title2.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.8))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .id("early-\(early.key)")
                    }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 14)
            }
            .onChange(of: session.board.rows.count) { scrollToBottom(proxy) }
            .onChange(of: session.board.earlyTranslations.count) { scrollToBottom(proxy) }
            .onChange(of: session.firstAudioSeconds.count) { scrollToBottom(proxy) }
        }
        .background(.white.opacity(0.04))
        .overlay(alignment: .top) {
            Rectangle()
                .fill(.white.opacity(0.08))
                .frame(height: 1)
        }
    }

    // MARK: State

    private var soundscapeMode: SoundscapeView.Mode {
        switch session.status {
        case .listening: .listening
        case .speaking: .speaking
        case .translating: .thinking
        case .paused, .micOff, .stopped: .idle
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
        if let early = session.board.earlyTranslations.keys.max() {
            withAnimation { proxy.scrollTo("early-\(early)", anchor: .bottom) }
            return
        }
        guard let last = session.board.rows.last else { return }
        withAnimation {
            proxy.scrollTo(last.id, anchor: .bottom)
        }
    }

    // The web's Tailwind colors.
    static let slate200 = Color(hex: 0xE2E8F0)
    static let slate400 = Color(hex: 0x94A3B8)
    static let red = Color(hex: 0xF87171)
    static let green = Color(hex: 0x34D399)
}

/// One phrase: what was said, its translation under it, and how long they took.
private struct TranscriptRowView: View {
    let row: TranscriptBoard.Row
    /// From submit to the first spoken sentence, once it's known.
    let audioSeconds: Double?
    /// Text only: the translation is read, not heard, so it's bigger.
    var large = false

    var body: some View {
        switch row {
        case .translated(let entry):
            VStack(alignment: .leading, spacing: 4) {
                Text(entry.source)
                    .font(.subheadline)
                    .foregroundStyle(TranslatorView.slate400)
                Text(entry.target)
                    .font(large ? .title2.weight(.semibold) : .title3.weight(.medium))
                    .foregroundStyle(.white)
                    // Failed validation: shown and spoken, but not remembered.
                    .opacity(entry.isValid ? 1 : 0.45)
                Text(timings(entry))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(TranslatorView.slate400.opacity(0.7))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .textSelection(.enabled)
        case .unintelligible:
            Text("Couldn't make that out")
                .font(.subheadline)
                .italic()
                .foregroundStyle(TranslatorView.slate400)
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

/// The web's live dot: green and pulsing while listening, gray otherwise.
private struct StatusDot: View {
    let isLive: Bool

    var body: some View {
        Circle()
            .fill(isLive ? Color(hex: 0x10B981) : Color(hex: 0x52525B))
            .frame(width: 10, height: 10)
            .phaseAnimator(isLive ? [1.0, 0.5] : [1.0]) { dot, opacity in
                dot.opacity(opacity)
            } animation: { _ in
                .easeInOut(duration: 1)
            }
    }
}

/// The web's theme buttons, as three swatches.
private struct ThemePicker: View {
    @Binding var selection: SoundscapeTheme

    var body: some View {
        HStack(spacing: 4) {
            ForEach(SoundscapeTheme.allCases) { theme in
                Button {
                    selection = theme
                } label: {
                    Circle()
                        .fill(theme.palette.primary)
                        .frame(width: 18, height: 18)
                        .padding(4)
                        .overlay(Circle().stroke(.white.opacity(selection == theme ? 0.7 : 0), lineWidth: 1.5))
                        .frame(width: 36, height: 36)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(theme.name) theme")
                .accessibilityAddTraits(selection == theme ? .isSelected : [])
            }
        }
        .padding(4)
        .background(.black.opacity(0.3), in: Capsule())
        .overlay(Capsule().stroke(TranslatorView.slate200.opacity(0.25), lineWidth: 1))
    }
}

/// The web's control buttons: translucent white, or tinted when `tint` is set.
private struct PillButtonStyle: ButtonStyle {
    let tint: Color?

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        configuration.label
            .foregroundStyle(tint ?? .white.opacity(0.8))
            .background((tint ?? .white).opacity(configuration.isPressed ? 0.28 : (tint == nil ? 0.05 : 0.2)), in: shape)
            .overlay(shape.stroke((tint ?? .white).opacity(tint == nil ? 0.1 : 0.3), lineWidth: 1))
    }
}

private struct Banner: View {
    let text: String
    let systemImage: String
    let tint: Color

    var body: some View {
        Label(text, systemImage: systemImage)
            .font(.footnote.weight(.semibold))
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(10)
            .background(tint.opacity(0.85), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}
