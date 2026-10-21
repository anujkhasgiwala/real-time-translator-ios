import ModelStore
import SwiftUI

/// The first launch: the files to download, their sizes, and the download's progress.
struct SetupView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Download the models")
                        .font(.largeTitle.bold())
                    Text("Translator runs entirely on this iPhone. It downloads these files once, and then works offline.")
                        .foregroundStyle(.secondary)
                }
                files
                Label(
                    "About \(Format.bytes(AppModel.downloadSize)). Use Wi-Fi, and keep Translator open until it's done.",
                    systemImage: "wifi"
                )
                .font(.callout)
                .foregroundStyle(.secondary)
                status
            }
            .padding(24)
        }
    }

    private var files: some View {
        VStack(spacing: 0) {
            ForEach(AppModel.packs) { pack in
                let isReady = model.readyPacks.contains(pack.id)
                ForEach(pack.files, id: \.name) { file in
                    HStack(spacing: 12) {
                        Image(systemName: isReady ? "checkmark.circle.fill" : "arrow.down.circle")
                            .foregroundStyle(isReady ? Color.green : Color.secondary)
                        Text(file.name)
                            .font(.callout.monospaced())
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer()
                        Text(Format.bytes(file.size))
                            .font(.callout.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 10)
                    Divider()
                }
            }
        }
    }

    @ViewBuilder
    private var status: some View {
        switch model.setup {
        case .checking, .ready:
            ProgressView()
                .frame(maxWidth: .infinity)
        case .needed:
            wideButton("Download") { model.download() }
        case .downloading(let step):
            VStack(alignment: .leading, spacing: 12) {
                if let file = step.verifying {
                    // Its own step: hashing 2.6 GB takes a while, with no bytes moving.
                    HStack(spacing: 12) {
                        ProgressView()
                        Text("Checking \(file)…")
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Text("Each file is checked against its pinned SHA-256 before it's used.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    ProgressView(value: Double(step.done), total: Double(max(step.total, 1)))
                    Text("\(Format.bytes(step.done)) of \(Format.bytes(step.total))")
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Button("Stop", role: .cancel) { model.stopDownload() }
            }
        case .stopped:
            VStack(alignment: .leading, spacing: 12) {
                Text("The download stopped. It picks up where it left off.")
                    .foregroundStyle(.secondary)
                wideButton("Resume") { model.download() }
            }
        case .failed(let message):
            VStack(alignment: .leading, spacing: 12) {
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .textSelection(.enabled)
                wideButton("Retry") { model.download() }
            }
        }
    }

    private func wideButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
    }
}
