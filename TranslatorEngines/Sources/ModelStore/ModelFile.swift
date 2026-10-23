import Foundation

/// A file the app downloads from Hugging Face, pinned to one revision so it can't
/// change under the app.
public struct ModelFile: Sendable, Hashable {
    /// The local file name.
    public let name: String
    public let url: URL
    public let size: Int64
    /// Lowercase hex.
    public let sha256: String

    public init(repo: String, revision: String, path: String, size: Int64, sha256: String) {
        self.name = URL(fileURLWithPath: path).lastPathComponent
        self.url = URL(string: "https://huggingface.co/\(repo)/resolve/\(revision)/\(path)")!
        self.size = size
        self.sha256 = sha256
    }

    init(name: String, url: URL, size: Int64, sha256: String) {
        self.name = name
        self.url = url
        self.size = size
        self.sha256 = sha256
    }
}

/// Files that are downloaded, and loaded, together.
public struct ModelPack: Sendable, Hashable, Identifiable {
    /// Names the pack's folder in the store, so it's a plain file name.
    public let id: String
    public let files: [ModelFile]

    /// The files share the pack's folder, so their names must differ.
    public init(id: String, files: [ModelFile]) {
        precondition(Set(files.map(\.name)).count == files.count, "Two files in pack \(id) have the same name")
        self.id = id
        self.files = files
    }

    public var totalSize: Int64 { files.reduce(0) { $0 + $1.size } }
}

/// The pinned files the app uses. Sizes and hashes are what Hugging Face reports
/// for these revisions.
public enum ModelCatalog {
    public static let gemmaE2B = ModelPack(id: "gemma-4-E2B", files: [
        ModelFile(
            repo: "litert-community/gemma-4-E2B-it-litert-lm",
            revision: "b3ca0d2f076785a8f4b2219ddbd2bdb99954eae1",
            path: "gemma-4-E2B-it.litertlm",
            size: 2_588_147_712,
            sha256: "181938105e0eefd105961417e8da75903eacda102c4fce9ce90f50b97139a63c"
        ),
    ])

    public static let gemmaE4B = ModelPack(id: "gemma-4-E4B", files: [
        ModelFile(
            repo: "litert-community/gemma-4-E4B-it-litert-lm",
            revision: "2eee7ac325f20eb8c9ac1d0e972f7c84663062da",
            path: "gemma-4-E4B-it.litertlm",
            size: 3_659_530_240,
            sha256: "0b2a8980ce155fd97673d8e820b4d29d9c7d99b8fa6806f425d969b145bd52e0"
        ),
    ])

    private static let kokoroRepo = "csukuangfj/kokoro-multi-lang-v1_0"
    private static let kokoroRevision = "f7b96bb6bef5c5da4d3aa4f4e0498fbbf62dc78b"

    /// Kokoro's model, voices and tokens. Its espeak-ng data ships in the app bundle.
    public static let kokoro = ModelPack(id: "kokoro-multi-lang-v1_0", files: [
        ModelFile(
            repo: kokoroRepo,
            revision: kokoroRevision,
            path: "model.onnx",
            size: 325_560_556,
            sha256: "b40f62b166ac8164b0627ef48a0b358eda0985e272fb03ef5252e7206305da11"
        ),
        ModelFile(
            repo: kokoroRepo,
            revision: kokoroRevision,
            path: "voices.bin",
            size: 28_200_960,
            sha256: "1c5a5b983d3d50d8586d437a51f3faa2da7919ce76a013c081e65671a3447c29"
        ),
        ModelFile(
            repo: kokoroRepo,
            revision: kokoroRevision,
            path: "tokens.txt",
            size: 687,
            sha256: "6ebb6bb288f20f3ae8d004d3c2ca27697da27c037d75e81a60e2a6a663f95425"
        ),
    ])

    private static let supertonicRepo = "supertone-oss-archive/supertonic-3"
    private static let supertonicRevision = "aafc6e32416a594460b32413efc49d7fe4ce6d46"

    /// Supertonic 3: its four ONNX models, their config, the table that turns characters
    /// into ids, and the ten preset voices. The files share one folder, by name.
    public static let supertonic = ModelPack(id: "supertonic-3", files: [
        ModelFile(
            repo: supertonicRepo,
            revision: supertonicRevision,
            path: "onnx/duration_predictor.onnx",
            size: 3_700_147,
            sha256: "c3eb91414d5ff8a7a239b7fe9e34e7e2bf8a8140d8375ffb14718b1c639325db"
        ),
        ModelFile(
            repo: supertonicRepo,
            revision: supertonicRevision,
            path: "onnx/text_encoder.onnx",
            size: 36_416_150,
            sha256: "c7befd5ea8c3119769e8a6c1486c4edc6a3bc8365c67621c881bbb774b9902ff"
        ),
        ModelFile(
            repo: supertonicRepo,
            revision: supertonicRevision,
            path: "onnx/vector_estimator.onnx",
            size: 256_534_781,
            sha256: "883ac868ea0275ef0e991524dc64f16b3c0376efd7c320af6b53f5b780d7c61c"
        ),
        ModelFile(
            repo: supertonicRepo,
            revision: supertonicRevision,
            path: "onnx/vocoder.onnx",
            size: 101_424_195,
            sha256: "085de76dd8e8d5836d6ca66826601f615939218f90e519f70ee8a36ed2a4c4ba"
        ),
        ModelFile(
            repo: supertonicRepo,
            revision: supertonicRevision,
            path: "onnx/tts.json",
            size: 8_253,
            sha256: "42078d3aef1cd43ab43021f3c54f47d2d75ceb4e75f627f118890128b06a0d09"
        ),
        ModelFile(
            repo: supertonicRepo,
            revision: supertonicRevision,
            path: "onnx/unicode_indexer.json",
            size: 277_676,
            sha256: "9bf7346e43883a81f8645c81224f786d43c5b57f3641f6e7671a7d6c493cb24f"
        ),
        ModelFile(
            repo: supertonicRepo,
            revision: supertonicRevision,
            path: "voice_styles/F1.json",
            size: 292_046,
            sha256: "bbdec6ee00231c2c742ad05483df5334cab3b52fda3ba38e6a07059c4563dbc2"
        ),
        ModelFile(
            repo: supertonicRepo,
            revision: supertonicRevision,
            path: "voice_styles/F2.json",
            size: 292_423,
            sha256: "7c722c6a72707b1a77f035d67f0d1351ba187738e06f7683e8c72b1df3477fc6"
        ),
        ModelFile(
            repo: supertonicRepo,
            revision: supertonicRevision,
            path: "voice_styles/F3.json",
            size: 290_794,
            sha256: "12f6ef2573baa2defa1128069cb59f203e3ab67c92af77b42df8a0e3a2f7c6ab"
        ),
        ModelFile(
            repo: supertonicRepo,
            revision: supertonicRevision,
            path: "voice_styles/F4.json",
            size: 291_808,
            sha256: "c2fa764c1225a76dfc3e2c73e8aa4f70d9ee48793860eb34c295fff01c2e032b"
        ),
        ModelFile(
            repo: supertonicRepo,
            revision: supertonicRevision,
            path: "voice_styles/F5.json",
            size: 291_479,
            sha256: "45966e73316415626cf41a7d1c6f3b4c70dbc1ba2bee5c1978ef0ce33244fc8d"
        ),
        ModelFile(
            repo: supertonicRepo,
            revision: supertonicRevision,
            path: "voice_styles/M1.json",
            size: 291_748,
            sha256: "e35604687f5d23694b8e91593a93eec0e4eca6c0b02bb8ed69139ab2ea6b0a5b"
        ),
        ModelFile(
            repo: supertonicRepo,
            revision: supertonicRevision,
            path: "voice_styles/M2.json",
            size: 292_055,
            sha256: "b76cbf62bac707c710cf0ae5aba5e31eea1a6339a9734bfae33ab98499534a50"
        ),
        ModelFile(
            repo: supertonicRepo,
            revision: supertonicRevision,
            path: "voice_styles/M3.json",
            size: 290_198,
            sha256: "ea1ac35ccb91b0d7ecad533a2fbd0eec10c91513d8951e3b25fbba99954e159b"
        ),
        ModelFile(
            repo: supertonicRepo,
            revision: supertonicRevision,
            path: "voice_styles/M4.json",
            size: 291_522,
            sha256: "ca8eefad4fcd989c9379032ff3e50738adc547eeb5e221b82593a6d7b3bac303"
        ),
        ModelFile(
            repo: supertonicRepo,
            revision: supertonicRevision,
            path: "voice_styles/M5.json",
            size: 291_469,
            sha256: "dd22b92740314321f8ae11c5e87f8dd60d060f15dd3a632b5adf77f471f77af2"
        ),
    ])
}
