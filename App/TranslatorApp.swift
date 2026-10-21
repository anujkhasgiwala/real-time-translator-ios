import SwiftUI

@main
struct TranslatorApp: App {
    @State private var model = AppModel()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
        }
    }
}

/// Setup while files are missing or downloading, then "Preparing model…" while the
/// engines load.
struct RootView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Group {
            if model.setup != .ready {
                SetupView()
            } else if model.engines == nil {
                PreparingView()
            } else {
                ContentUnavailableView("Ready", systemImage: "checkmark.circle", description: Text("The models are loaded."))
            }
        }
        .task { await model.launch() }
    }
}
