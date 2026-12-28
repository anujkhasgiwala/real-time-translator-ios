@preconcurrency import AVFoundation
import SwiftUI
import TranslatorCore
#if os(iOS)
import UIKit
#endif

/// Pick the languages, check the mic, and start.
struct StartView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    @State private var permission = AVAudioApplication.shared.recordPermission
    @State private var showsSettings = false
    @State private var isStarting = false
    @State private var showsImageTranslation = false
    @State private var showsHistory = false

    var body: some View {
        @Bindable var model = model
        NavigationStack {
            Form {
                if let warning = Signing.profile?.warning(now: .now) {
                    Section {
                        Label(warning, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                    }
                }
                Section("Translate") {
                    Picker("From", selection: $model.sourceLanguage) {
                        ForEach(Language.allCases) { Text($0.rawValue).tag($0) }
                    }
                    Button {
                        model.direction = model.direction.reversed
                    } label: {
                        Label("Swap languages", systemImage: "arrow.up.arrow.down")
                    }
                    Picker("Into", selection: $model.targetLanguage) {
                        ForEach(Language.allCases) { Text($0.rawValue).tag($0) }
                    }
                }
                Section {
                    Toggle(isOn: $model.speaksTranslations) {
                        Label("Speak translations", systemImage: model.speaksTranslations ? "speaker.wave.2" : "text.bubble")
                    }
                    Toggle(isOn: $model.groupConversation) {
                        Label("Group conversation", systemImage: "person.3")
                    }
                } header: {
                    Text("Conversation")
                } footer: {
                    if model.groupConversation && model.speaksTranslations {
                        Text("In a group, turn Speak translations off: while the phone speaks, the mic is closed and the next speaker is missed.")
                    }
                }
                Section {
                    NamesField(text: $model.namesList)
                } header: {
                    Text("Names in this conversation")
                } footer: {
                    Text("People, restaurants, streets you expect to hear, separated by commas. Gemma spells them like this and keeps them untranslated. You can change them during the session too.")
                }
                if model.translatesImages {
                    Section("Photo") {
                        Button {
                            showsImageTranslation = true
                        } label: {
                            Label("Translate a photo", systemImage: "camera.viewfinder")
                        }
                        .disabled(model.engines == nil || model.diagnostics.isRunning)
                    }
                }
                Section("Microphone") {
                    microphone
                }
            }
            .navigationTitle("Translator")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        showsHistory = true
                    } label: {
                        Label("History", systemImage: "clock.arrow.circlepath")
                    }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        showsSettings = true
                    } label: {
                        Label("Settings", systemImage: "gearshape")
                    }
                }
            }
            .safeAreaInset(edge: .bottom) {
                startButton
            }
            .sheet(isPresented: $showsHistory) {
                NavigationStack {
                    HistoryView()
                }
            }
            .sheet(isPresented: $showsImageTranslation) {
                NavigationStack {
                    ImageTranslationView()
                }
            }
            .sheet(isPresented: $showsSettings) {
                NavigationStack {
                    SettingsView()
                }
            }
            .alert("Translator couldn't start", isPresented: $model.showsStartError) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(model.startError ?? "")
            }
            .onChange(of: scenePhase) { _, phase in
                // Back from Settings, where the mic may have been turned on.
                if phase == .active {
                    permission = AVAudioApplication.shared.recordPermission
                }
            }
        }
    }

    private var startButton: some View {
        VStack(spacing: 8) {
            if model.diagnostics.isRunning {
                // A session and Diagnostics would share the engines.
                Text("Diagnostics is running.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            Button {
                Task { await start() }
            } label: {
                Group {
                    if model.engines == nil {
                        // A load after the first takes seconds: the model is freed whenever
                        // Translator goes to the background.
                        HStack(spacing: 8) {
                            ProgressView()
                            Text("Loading model…")
                        }
                    } else if isStarting {
                        HStack(spacing: 8) {
                            ProgressView()
                            Text("Starting…")
                        }
                    } else {
                        Text("Start")
                    }
                }
                .font(.headline)
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(model.engines == nil || isStarting || permission == .denied || model.diagnostics.isRunning)
        }
        .padding()
    }

    @ViewBuilder
    private var microphone: some View {
        switch permission {
        case .granted:
            Label("Translator uses the microphone", systemImage: "mic.fill")
        case .denied:
            VStack(alignment: .leading, spacing: 8) {
                Label("Microphone access is off", systemImage: "mic.slash.fill")
                    .foregroundStyle(.red)
                Text("Translator needs the microphone to hear the speaker. Turn it on in Settings → Privacy & Security → Microphone → Translator.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                #if os(iOS)
                Button("Open Settings") {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        openURL(url)
                    }
                }
                #endif
            }
        default:
            Label("Translator asks for the microphone when you start", systemImage: "mic")
        }
    }

    private func start() async {
        isStarting = true
        defer { isStarting = false }
        if permission != .granted {
            // Asks the first time; after a denial it just says no.
            _ = await AVAudioApplication.requestRecordPermission()
            permission = AVAudioApplication.shared.recordPermission
        }
        guard permission == .granted else { return }
        await model.startSession()
    }
}
