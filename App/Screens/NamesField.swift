import SwiftUI
import TranslatorCore

/// The names list: one field, with a button that clears it for the next conversation.
struct NamesField: View {
    @Binding var text: String

    var body: some View {
        HStack(alignment: .top) {
            TextField("Anuj, Priya, Taquería El Farolito", text: $text, axis: .vertical)
                .lineLimit(1...5)
                .autocorrectionDisabled()
            if !text.isEmpty {
                Button {
                    text = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Clear names")
            }
        }
    }
}

/// Changing the names during a session: they apply from the next phrase.
struct SessionNamesSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let session: TranslatorSession

    var body: some View {
        @Bindable var model = model
        Form {
            Section {
                NamesField(text: $model.namesList)
            } footer: {
                Text("Separated by commas. They apply from the next phrase.")
            }
        }
        .navigationTitle("Names")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Done") { dismiss() }
            }
        }
        .onChange(of: model.namesList) { _, list in
            session.setNames(PromptBuilder.names(from: list))
        }
    }
}
