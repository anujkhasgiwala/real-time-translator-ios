import PhotosUI
import SwiftUI
import TranslatorCore
#if os(iOS)
import UIKit
#endif

/// Translates the text in one photo, taken with the camera or picked from the library, into
/// the Start screen's target language.
struct ImageTranslationView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var pickedItem: PhotosPickerItem?
    @State private var image: UIImage?
    @State private var answer = ""
    @State private var isWorking = false
    @State private var failure: String?
    @State private var showsCamera = false
    @State private var work: Task<Void, Never>?
    @State private var seconds: Double?

    var body: some View {
        Form {
            Section {
                HStack {
                    PhotosPicker(selection: $pickedItem, matching: .images) {
                        Label("Library", systemImage: "photo.on.rectangle")
                    }
                    Spacer()
                    if UIImagePickerController.isSourceTypeAvailable(.camera) {
                        Button {
                            showsCamera = true
                        } label: {
                            Label("Camera", systemImage: "camera")
                        }
                    }
                }
                .buttonStyle(.borderless)
                .disabled(isWorking)
            } footer: {
                Text("Into \(model.direction.target.rawValue). Change the language on the Start screen.")
            }
            if let image {
                Section {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                        .frame(maxHeight: 220)
                        .frame(maxWidth: .infinity)
                }
            }
            if isWorking && answer.isEmpty {
                Section {
                    HStack(spacing: 8) {
                        ProgressView()
                        Text("Reading the text…")
                    }
                }
            }
            result
            if let failure {
                Section {
                    Label(failure, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                }
            }
        }
        .navigationTitle("Translate a photo")
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Done") { dismiss() }
            }
        }
        .onChange(of: pickedItem) { _, item in
            guard let item else { return }
            Task {
                if let data = try? await item.loadTransferable(type: Data.self), let picked = UIImage(data: data) {
                    translate(picked)
                } else {
                    failure = "Couldn't open that photo."
                }
            }
        }
        .fullScreenCover(isPresented: $showsCamera) {
            CameraPicker { taken in
                showsCamera = false
                if let taken { translate(taken) }
            }
            .ignoresSafeArea()
        }
        .onDisappear { work?.cancel() }
    }

    @ViewBuilder
    private var result: some View {
        if !answer.isEmpty {
            switch ImageTranslation.parse(answer, direction: model.direction) {
            case .translated(let original, let translation):
                Section(model.direction.target.rawValue) {
                    Text(translation)
                        .font(.title3.weight(.medium))
                        .textSelection(.enabled)
                }
                if !original.isEmpty {
                    Section("Original") {
                        Text(original)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                }
                if let seconds {
                    Section {
                        Text("\(Format.seconds(seconds))")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
            case .noText:
                if !isWorking {
                    Section { Text("No text found in this photo.").foregroundStyle(.secondary) }
                }
            case .unformatted(let text):
                Section { Text(text).textSelection(.enabled) }
            }
        }
    }

    private func translate(_ picked: UIImage) {
        work?.cancel()
        image = picked
        answer = ""
        failure = nil
        seconds = nil
        guard let jpeg = Self.jpeg(picked), let stream = model.translateImage(jpeg) else {
            failure = "Gemma isn't ready for photos yet. Wait for it to load, with Image translation on in Settings."
            return
        }
        isWorking = true
        let start = ContinuousClock.now
        work = Task {
            defer { isWorking = false }
            do {
                for try await piece in stream {
                    answer += piece
                }
                seconds = start.duration(to: .now).asSeconds
            } catch is CancellationError {
            } catch {
                failure = describe(error)
            }
        }
    }

    /// The photo at most 1,024 points on its longer side, as JPEG: Gemma's vision encoder
    /// scales it down anyway, and a 12 MP photo would only cost memory.
    private static func jpeg(_ image: UIImage) -> Data? {
        let longest = max(image.size.width, image.size.height)
        let scale = min(1, 1024 / max(longest, 1))
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let resized = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
        return resized.jpegData(compressionQuality: 0.85)
    }
}

/// The camera, for one photo.
private struct CameraPicker: UIViewControllerRepresentable {
    let done: (UIImage?) -> Void

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ controller: UIImagePickerController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(done: done) }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let done: (UIImage?) -> Void

        init(done: @escaping (UIImage?) -> Void) { self.done = done }

        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            done(info[.originalImage] as? UIImage)
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            done(nil)
        }
    }
}
