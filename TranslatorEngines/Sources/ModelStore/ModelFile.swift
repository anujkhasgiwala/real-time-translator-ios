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
}
