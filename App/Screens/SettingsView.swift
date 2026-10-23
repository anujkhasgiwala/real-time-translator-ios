import SwiftUI

/// The models and their storage, deleting them, and the phrase detector's threshold.
struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var storage: [AppModel.StorageItem] = []
    @State private var confirmsDelete = false

    var body: some View {
        @Bindable var model = model
        Form {
            Section {
                LabeledContent("Translation", value: "Gemma 4 E2B, on the GPU")
                LabeledContent("Voice", value: "Kokoro")
                LabeledContent("Japanese and Malay voice", value: "The iPhone's")
            } header: {
                Text("Models")
            } footer: {
                Text("Kokoro can't speak Japanese or Malay, so the iPhone's own voices do, also on the phone. A better voice downloaded in the iPhone's Settings, under Accessibility, is used once it's there.")
            }
            Section {
                Toggle("Use earlier phrases as context", isOn: $model.usesContext)
            } footer: {
                Text("When on, Gemma hears each phrase with the session's last 10, as the web app's server does, marked as reference only, so it translates just the new phrase. It applies from the next Start.")
            }
            Section {
                Toggle("Speculative decoding", isOn: $model.usesSpeculativeDecoding)
            } footer: {
                Text("Experimental. Gemma's draft model guesses a few words ahead and Gemma checks them in one step, which can make answers faster. The first phrase with it on takes longer while the draft model loads. It applies from the next phrase.")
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
