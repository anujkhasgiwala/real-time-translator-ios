import SwiftUI

/// The models and their storage, deleting them, and the phrase detector's threshold.
struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var storage: [AppModel.StorageItem] = []
    @State private var confirmsDelete = false
    @State private var confirmsHistoryDelete = false

    var body: some View {
        @Bindable var model = model
        Form {
            Section("Models") {
                LabeledContent("Translation", value: "Gemma 4 E2B, on the GPU")
                LabeledContent("Voice", value: "Supertonic 3")
            }
            if let expirationText = Signing.expirationText {
                Section {
                    LabeledContent("Signed until", value: expirationText)
                } header: {
                    Text("Signature")
                } footer: {
                    Text("A free Apple ID signs Translator for 7 days. On the Mac, scripts/renew.sh installs a new signature when fewer than 2 days are left.")
                }
            }
            Section {
                Toggle("Speak translations", isOn: $model.speaksTranslations)
            } header: {
                Text("Output")
            } footer: {
                Text("Off shows the translations as text only, so you can read along without the phone talking over the speakers. The mic then stays open the whole time: while the phone speaks, it's closed, and what someone says then is lost. It applies from the next Start.")
            }
            Section {
                Toggle("Group conversation", isOn: $model.groupConversation)
            } footer: {
                Text("For several people speaking the same language. Gemma is told a phrase may hold more than one speaker, it hears the last 5 phrases as context instead of 3, and the mic's automatic gain is off so farther voices aren't turned down. Works best with Speak translations off. It applies from the next Start.")
            }
            Section {
                Toggle("Save conversations", isOn: $model.savesHistory)
                Button("Delete History", role: .destructive) {
                    confirmsHistoryDelete = true
                }
            } header: {
                Text("History")
            } footer: {
                Text("Each session's transcript is kept on this iPhone, under History on the Start screen. Nothing is sent anywhere. It applies from the next Start.")
            }
            Section {
                Toggle("Image translation", isOn: $model.translatesImages)
                    .disabled(model.diagnostics.isRunning)
            } footer: {
                Text("Loads Gemma's vision encoder, so Start can translate the text in a photo. It takes more memory while Translator runs. Changing it reloads Gemma.")
            }
            Section {
                Toggle("Use earlier phrases as context", isOn: $model.usesContext)
            } footer: {
                Text("When on, Gemma hears each phrase with the session's last 3, marked as reference only, so it translates just the new phrase. The web app's server sends 10; fewer keep the prompt short, so answers come sooner. It applies from the next Start.")
            }
            Section {
                Toggle("Translation first", isOn: $model.translatesFirst)
            } footer: {
                Text("When on, Gemma writes the translation before the transcript, so the voice starts about 0.2 s sooner. On the Mac it slipped a number slightly more often, and some Hindi transcripts came out in Latin letters. It applies from the next Start.")
            }
            Section {
                Toggle("Speculative decoding", isOn: $model.usesSpeculativeDecoding)
            } footer: {
                Text("On by default. Gemma's draft model guesses a few words ahead and Gemma checks them in one step, which can make answers faster. The draft model loads with Gemma; turned on later, it loads with the first phrase, which takes longer. It applies from the next phrase.")
            }
            Section {
                ForEach(storage) { item in
                    LabeledContent(item.name, value: Format.bytes(item.bytes))
                }
                Button("Delete Models", role: .destructive) {
                    confirmsDelete = true
                }
                .disabled(model.diagnostics.isRunning)
            } header: {
                Text("Storage")
            } footer: {
                Text("Deleting the models frees the space and goes back to the download screen.")
            }
            Section {
                Slider(value: $model.micThreshold, in: AppModel.thresholdRange, step: 0.001) {
                    Text("Threshold")
                } minimumValueLabel: {
                    Image(systemName: "speaker.wave.1")
                } maximumValueLabel: {
                    Image(systemName: "speaker.wave.3")
                }
                LabeledContent("Threshold", value: String(format: "%.3f", model.micThreshold))
            } header: {
                Text("Phrase detection")
            } footer: {
                Text("Sound at or above this level counts as speech. Lower it if quiet speech is missed, raise it if background noise starts phrases. It applies from the next Start.")
            }
            Section {
                NavigationLink("Diagnostics") {
                    DiagnosticsView()
                }
            }
        }
        .navigationTitle("Settings")
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Done") { dismiss() }
            }
        }
        .task {
            storage = await model.storageUsed()
        }
        .confirmationDialog("Delete every saved conversation?", isPresented: $confirmsHistoryDelete, titleVisibility: .visible) {
            Button("Delete History", role: .destructive) {
                Task { try? await model.history.deleteAll() }
            }
        }
        .confirmationDialog("Delete the downloaded models?", isPresented: $confirmsDelete, titleVisibility: .visible) {
            Button("Delete Models", role: .destructive) {
                dismiss()
                Task { await model.deleteModels() }
            }
        } message: {
            Text("They take \(Format.bytes(storage.reduce(0) { $0 + $1.bytes })). Translator can't work until they're downloaded again.")
        }
    }
}
