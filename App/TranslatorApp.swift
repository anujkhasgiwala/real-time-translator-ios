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

/// Setup while files are missing or downloading, "Preparing model…" while the engines
/// load, then Start, or Translator while a session is on screen. Settings is a sheet
/// over Start.
struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Group {
            if model.setup != .ready {
                SetupView()
            } else if model.engines == nil {
                PreparingView()
            } else if let session = model.session {
                TranslatorView(session: session)
            } else {
                StartView()
            }
        }
        .task { await model.launch() }
        .onChange(of: scenePhase) { _, phase in
            model.sceneChanged(isActive: phase == .active)
        }
    }
}
