import SwiftUI

@main
struct TranslatorApp: App {
    @State private var model = AppModel()

    init() {
        Signing.noteAtLaunch()
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
        }
    }
}

/// Setup while files are missing or downloading, Translator while a session is on screen,
/// "Preparing model…" during the first load or after a failed one, and Start otherwise,
/// which waits on its button for a load in progress. Settings is a sheet over Start, and
/// Diagnostics is reached from Settings, or comes up by itself with -runDiagnostics.
struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        @Bindable var model = model
        Group {
            if model.setup != .ready {
                SetupView()
            } else if let session = model.session {
                TranslatorView(session: session)
            } else if model.showsPreparing {
                PreparingView()
            } else {
                StartView()
            }
        }
        .task { await model.launch() }
        .onChange(of: scenePhase) { _, phase in
            model.sceneChanged(to: phase)
        }
        .sheet(isPresented: $model.showsLaunchDiagnostics) {
            NavigationStack {
                DiagnosticsView()
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { model.showsLaunchDiagnostics = false }
                        }
                    }
            }
        }
    }
}
