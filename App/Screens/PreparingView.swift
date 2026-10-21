import SwiftUI

/// "Preparing model…" during the first load, with the time so far: it builds LiteRT-LM's
/// GPU cache and takes about 2 minutes. Later loads take seconds and wait behind Start
/// instead. A failure shows here, with Retry.
struct PreparingView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 20) {
            switch model.loading {
            case .loading(let since, _):
                ProgressView()
                    .controlSize(.large)
                Text("Preparing model…")
                    .font(.title2.bold())
                TimelineView(.periodic(from: since, by: 1)) { context in
                    Text(Format.clock(context.date.timeIntervalSince(since)))
                        .font(.title3.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Text("The first time, this takes about 2 minutes while the model is prepared for this iPhone's GPU. Keep Translator open.")
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
            case .failed(let message):
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.largeTitle)
                    .foregroundStyle(.orange)
                Text("The models didn't load")
                    .font(.title2.bold())
                Text(message)
                    .font(.callout)
                    .multilineTextAlignment(.center)
                    .textSelection(.enabled)
                Button("Retry") { model.retryLoading() }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
            case .idle, .loaded:
                ProgressView()
                    .controlSize(.large)
            }
        }
        .padding(32)
    }
}
