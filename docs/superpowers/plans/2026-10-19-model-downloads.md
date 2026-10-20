# Model Downloads Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** The app downloads its model files itself, safely. Each file is pinned to a Hugging Face revision, downloads resume after interruptions, a free-space check runs first, and nothing counts as ready until its size and SHA-256 match. Kokoro's espeak-ng data, which ships inside the app, is fetched by a script in `scripts/`.

**Architecture:**
- **A `ModelStore` library target** in the TranslatorEngines package. It is plain Foundation and CryptoKit, so it's tested on the Mac with only the Command Line Tools.
- **How a download works:**
  - Each file streams into `<name>.part` through a URLSession data task, and continues with an HTTP range request after an interruption.
  - A finished file is hashed in 4 MB chunks.
  - A `<name>.sha256` marker records a passed check, so launches never re-hash gigabytes.
- **The app's Setup screen,** in the Xcode plan, drives `ModelStore` with `ModelCatalog.gemmaE2B` and `ModelCatalog.kokoro`.

**Tech Stack:** Swift 6.4 (Swift 6 language mode), Swift Testing, Foundation (URLSession, URLProtocol for test stubs) and CryptoKit.

**Spec:** `docs/superpowers/specs/2026-10-18-ios-on-device-translator-design.md`, section 7.

**Prerequisite:** `docs/superpowers/plans/2026-10-19-gemma-engine-mac.md` is done, so the TranslatorEngines package and `scripts/test-engines.sh` exist.

**Status:** Done. Both tasks have landed (83d89b3 and 2f8bad8), and two rounds of review follow-ups changed their code afterwards:
- 3a19d91, where hashing reads through one reused 4 MB buffer instead of holding the whole file (2.6 GB for E2B), and stops when cancelled;
- 0a8ea43 and 9f793e2, where each pack keeps its files in `Models/<pack id>/` and the spec says so;
- ca881d2, 2c54fb2 and e10c578, where callers of one file share a transfer, `delete` stops every transfer in the pack's folder before it removes anything, and a cancelled caller touches nothing;
- 8f77b6b and 82dea5c, where a download is verified before it takes the file's place, ranges and free space are checked, progress is an enum with a verifying phase, and errors read as sentences;
- 07fd662, where a pack's files must have distinct names, and data that arrives after a failed write is dropped;
- ac5bdae and 46f6902, where `fetch-kokoro.sh` fails on a failed listing or model file and on an empty destination;
- 56a693a and 1d488a3, which split the sources and the tests into more files;
- 2b9e101, e7df14e, f1d4a6f, 425f0cd and 86837f0, which harden the tests.

The repo, not the code blocks below, is the reference for every file. Don't re-run a task: its "Create" steps would undo those follow-ups. The test counts in the steps and under "Done when", such as "38 tests with 5 skipped", are the plan's own; the suites have grown since. The API changed too; `ModelStore`'s doc comment and the "Setup (ModelStore)" section of `docs/superpowers/notes/2026-10-19-app-layer-notes.md` describe it.

---

## Ground rules

- **Repo:** `/Users/akhasgiwala/Personal/Projects/translator/real-time-translator-ios`. It is a local git repo with **no remote**. Never add a remote and never push.
- **Commits:** plain messages, with no AI-attribution lines or trailers.
- **Running tests:** use `scripts/test-engines.sh`. Extra arguments go to `swift test`.
- **Live tests:** the tests that download from Hugging Face run only with `HF_LIVE_TESTS=1`. They fetch about 28 MB.

## Facts this design relies on

All of these were checked on the Mac on 2026-10-19:
- **Range requests survive Hugging Face's redirects.** A `resolve/<revision>/...` URL redirects to a CDN, and URLSession keeps the `Range` header across the redirect. An interrupted 28 MB download resumed from its partial file.
- **The pinned SHA-256s in `ModelCatalog` match the real files:**
  - `voices.bin` and `tokens.txt` by downloading them through this code;
  - the Gemma files and `model.onnx` by the SHA-256 Hugging Face reports, and by the earlier Phase 0 downloads.
- **A test-stub quirk:** a URLProtocol stub that fails the connection right after sending data makes URLSession drop the undelivered bytes. The stub therefore fails 100 ms later, as a real network would.

## File map

```
real-time-translator-ios/
  TranslatorEngines/
    Package.swift                                   + ModelStore library and tests        (Task 1)
    Sources/ModelStore/
      ModelFile.swift          ModelFile, ModelPack, ModelCatalog (pinned files)           (Task 1)
      ModelStore.swift         download, resume, verify, locate, delete; FileDownload      (Task 1)
    Tests/ModelStoreTests/
      ModelStoreTests.swift    stub-server tests                                           (Task 1)
      LiveHuggingFaceTests.swift  real downloads; only with HF_LIVE_TESTS=1                (Task 1)
  scripts/fetch-kokoro.sh      moved from tools/mac-eval/                                  (Task 2)
  tools/mac-eval/README.md     points at the moved script                                  (Task 2)
  .gitignore                   comment names the script that fills Vendor/                 (Task 2)
  docs/superpowers/specs/2026-10-18-ios-on-device-translator-design.md   script name       (Task 2)
```

---

### Task 1: ModelStore

**Files:**
- Modify: `TranslatorEngines/Package.swift` (replace the whole file)
- Create: `TranslatorEngines/Sources/ModelStore/ModelFile.swift`
- Create: `TranslatorEngines/Sources/ModelStore/ModelStore.swift`
- Test: `TranslatorEngines/Tests/ModelStoreTests/ModelStoreTests.swift`
- Test: `TranslatorEngines/Tests/ModelStoreTests/LiveHuggingFaceTests.swift`

- [ ] **Step 1: Replace the package manifest**

```swift
// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "TranslatorEngines",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "GemmaEngine", targets: ["GemmaEngine"]),
        .library(name: "FixtureEval", targets: ["FixtureEval"]),
        .library(name: "ModelStore", targets: ["ModelStore"]),
        .executable(name: "engine-eval", targets: ["EngineEval"]),
    ],
    dependencies: [
        .package(path: "../TranslatorCore"),
        .package(url: "https://github.com/google-ai-edge/LiteRT-LM", exact: "0.18.0"),
    ],
    targets: [
        .target(name: "GemmaEngine", dependencies: [
            "TranslatorCore",
            .product(name: "LiteRTLM", package: "LiteRT-LM"),
        ]),
        .target(name: "FixtureEval", dependencies: ["TranslatorCore"]),
        .target(name: "ModelStore"),
        .executableTarget(name: "EngineEval", dependencies: ["FixtureEval", "GemmaEngine", "TranslatorCore"]),
        .testTarget(name: "GemmaEngineTests", dependencies: [
            "GemmaEngine",
            "TranslatorCore",
            .product(name: "LiteRTLM", package: "LiteRT-LM"),
        ]),
        .testTarget(name: "FixtureEvalTests", dependencies: ["FixtureEval", "TranslatorCore"]),
        .testTarget(name: "EngineEvalTests", dependencies: ["EngineEval"]),
        .testTarget(name: "ModelStoreTests", dependencies: ["ModelStore"]),
    ]
)
```

- [ ] **Step 2: Write the failing tests**

`ModelStoreTests.swift`:

```swift
import CryptoKit
import Foundation
import Testing
@testable import ModelStore

@Suite struct ModelStoreTests {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("ModelStoreTests-\(UUID().uuidString)")

    func makeStore(availableSpace: Int64 = .max) -> ModelStore {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubServer.self]
        return ModelStore(directory: directory, configuration: configuration, availableSpace: { _ in availableSpace })
    }

    @Test func downloadsVerifiesAndBecomesReady() async throws {
        let (file, body) = StubServer.file("model.bin")
        let pack = ModelPack(id: "test", files: [file])
        let store = makeStore()
        #expect(await !store.isReady(pack))

        try await store.download(pack)

        #expect(await store.isReady(pack))
        #expect(try Data(contentsOf: store.location(of: file)) == body)
        #expect(!FileManager.default.fileExists(atPath: directory.appendingPathComponent("model.bin.part").path))
    }

    @Test func resumesAPartialFileWithARangeRequest() async throws {
        let (file, body) = StubServer.file("model.bin")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try body.prefix(100_000).write(to: directory.appendingPathComponent("model.bin.part"))

        try await makeStore().download(ModelPack(id: "test", files: [file]))

        #expect(StubServer.requests(for: file.url).map { $0.value(forHTTPHeaderField: "Range") } == ["bytes=100000-"])
        #expect(try Data(contentsOf: directory.appendingPathComponent("model.bin")) == body)
    }

    @Test func startsOverWhenTheServerIgnoresTheRange() async throws {
        let (file, body) = StubServer.file("model.bin", honorsRange: false)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data(repeating: 7, count: 100_000).write(to: directory.appendingPathComponent("model.bin.part"))

        try await makeStore().download(ModelPack(id: "test", files: [file]))

        #expect(try Data(contentsOf: directory.appendingPathComponent("model.bin")) == body)
    }

    @Test func anInterruptedDownloadKeepsWhatItGotAndResumesLater() async throws {
        let (file, body) = StubServer.file("model.bin", failAfter: 120_000)
        let pack = ModelPack(id: "test", files: [file])
        let store = makeStore()

        await #expect(throws: URLError.self) { try await store.download(pack) }
        let part = directory.appendingPathComponent("model.bin.part")
        #expect(try Data(contentsOf: part) == body.prefix(120_000))

        StubServer.serve(file.url, body: body)
        try await store.download(pack)
        #expect(await store.isReady(pack))
        #expect(StubServer.requests(for: file.url).last?.value(forHTTPHeaderField: "Range") == "bytes=120000-")
    }

    @Test func aFileWithTheWrongHashIsRejectedAndRemoved() async throws {
        let (file, _) = StubServer.file("model.bin")
        StubServer.serve(file.url, body: Data(repeating: 1, count: Int(file.size)))  // right size, wrong bytes
        let pack = ModelPack(id: "test", files: [file])
        let store = makeStore()

        await #expect(throws: ModelStoreError.wrongHash(file: "model.bin")) { try await store.download(pack) }
        #expect(await !store.isReady(pack))
        #expect(!FileManager.default.fileExists(atPath: store.location(of: file).path))
    }

    @Test func aFileOfTheWrongSizeIsRejected() async throws {
        let (file, body) = StubServer.file("model.bin")
        StubServer.serve(file.url, body: body.prefix(1_000))
        await #expect(throws: ModelStoreError.wrongSize(file: "model.bin", expected: file.size, actual: 1_000)) {
            try await makeStore().download(ModelPack(id: "test", files: [file]))
        }
    }

    @Test func anErrorStatusIsReported() async throws {
        let (file, _) = StubServer.file("model.bin", status: 404)
        await #expect(throws: ModelStoreError.badStatus(404)) {
            try await makeStore().download(ModelPack(id: "test", files: [file]))
        }
    }

    @Test func refusesToStartWithoutRoomForTheRestPlusAMargin() async throws {
        let (file, _) = StubServer.file("model.bin")
        let store = makeStore(availableSpace: file.size + ModelStore.spaceMargin - 1)
        await #expect(throws: ModelStoreError.notEnoughSpace(needed: file.size + ModelStore.spaceMargin, available: file.size + ModelStore.spaceMargin - 1)) {
            try await store.download(ModelPack(id: "test", files: [file]))
        }
        #expect(StubServer.requests(for: file.url).isEmpty)
    }

    @Test func aPresentFileWithoutTheVerifiedMarkerIsNotReady() async throws {
        let (file, body) = StubServer.file("model.bin")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try body.write(to: directory.appendingPathComponent("model.bin"))
        #expect(await !makeStore().isReady(ModelPack(id: "test", files: [file])))
    }

    @Test func onlyMissingFilesAreFetchedAndProgressReachesTheTotal() async throws {
        let (first, _) = StubServer.file("a.bin")
        let (second, _) = StubServer.file("b.bin")
        let pack = ModelPack(id: "test", files: [first, second])
        let store = makeStore()
        try await store.download(ModelPack(id: "first", files: [first]))

        let reports = ProgressLog()
        try await store.download(pack) { done, total in reports.append(done, total) }

        #expect(StubServer.requests(for: first.url).count == 1)  // not fetched again
        let last = try #require(reports.last)
        #expect(last.0 == pack.totalSize && last.1 == pack.totalSize)
        #expect(reports.all.allSatisfy { $0.done >= first.size && $0.done <= pack.totalSize })
    }

    @Test func deleteRemovesFilesMarkersAndPartials() async throws {
        let (file, body) = StubServer.file("model.bin")
        let pack = ModelPack(id: "test", files: [file])
        let store = makeStore()
        try await store.download(pack)
        try body.prefix(10).write(to: directory.appendingPathComponent("model.bin.part"))

        try await store.delete(pack)

        #expect(await !store.isReady(pack))
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty)
    }

    @Test func theDirectoryIsExcludedFromBackup() async throws {
        let (file, _) = StubServer.file("model.bin")
        try await makeStore().download(ModelPack(id: "test", files: [file]))
        #expect(try directory.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
    }

    @Test func theCatalogPinsHuggingFaceRevisions() {
        for pack in [ModelCatalog.gemmaE2B, ModelCatalog.gemmaE4B, ModelCatalog.kokoro] {
            for file in pack.files {
                #expect(file.url.absoluteString.hasPrefix("https://huggingface.co/"))
                #expect(file.url.path.contains("/resolve/"))
                #expect(file.sha256.count == 64 && file.sha256 == file.sha256.lowercased())
                #expect(file.url.lastPathComponent == file.name)
            }
        }
        #expect(ModelCatalog.kokoro.files.map(\.name) == ["model.onnx", "voices.bin", "tokens.txt"])
    }
}

/// Serves canned files on a fake host, with Range support and scripted failures.
final class StubServer: URLProtocol, @unchecked Sendable {
    struct Behavior: Sendable {
        var body: Data
        var honorsRange = true
        var failAfter: Int?
        var status: Int?
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var behaviors: [URL: Behavior] = [:]
    nonisolated(unsafe) private static var log: [URLRequest] = []

    /// A random file served at a unique URL, and the ModelFile that pins it.
    static func file(
        _ name: String,
        bytes: Int = 300_000,
        honorsRange: Bool = true,
        failAfter: Int? = nil,
        status: Int? = nil
    ) -> (ModelFile, Data) {
        let body = Data((0..<bytes).map { _ in UInt8.random(in: 0...255) })
        let url = URL(string: "https://stub.test/\(UUID().uuidString)/\(name)")!
        lock.withLock {
            behaviors[url] = Behavior(body: body, honorsRange: honorsRange, failAfter: failAfter, status: status)
        }
        let hash = SHA256.hash(data: body).map { String(format: "%02x", $0) }.joined()
        return (ModelFile(name: name, url: url, size: Int64(bytes), sha256: hash), body)
    }

    static func serve(_ url: URL, body: Data) {
        lock.withLock { behaviors[url] = Behavior(body: body) }
    }

    static func requests(for url: URL) -> [URLRequest] {
        lock.withLock { log.filter { $0.url == url } }
    }

    override class func canInit(with request: URLRequest) -> Bool {
        request.url?.host == "stub.test"
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        let url = request.url!
        let behavior = Self.lock.withLock {
            Self.log.append(request)
            return Self.behaviors[url]
        }
        guard let behavior else {
            client?.urlProtocol(self, didFailWithError: URLError(.fileDoesNotExist))
            return
        }
        var body = behavior.body
        var status = 200
        if behavior.honorsRange,
           let range = request.value(forHTTPHeaderField: "Range"),
           let start = Int(range.dropFirst("bytes=".count).dropLast()) {
            body = behavior.body.subdata(in: start..<behavior.body.count)
            status = 206
        }
        let response = HTTPURLResponse(url: url, statusCode: behavior.status ?? status, httpVersion: "HTTP/1.1", headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if behavior.status == nil || behavior.status! < 400 {
            let end = min(behavior.failAfter ?? body.count, body.count)
            var offset = 0
            while offset < end {
                let next = min(offset + 64 * 1024, end)
                client?.urlProtocol(self, didLoad: body.subdata(in: offset..<next))
                offset = next
            }
        }
        if behavior.failAfter != nil {
            // Drop the connection a moment later, as a real network would. Failing at
            // once makes URLSession discard the bytes it hasn't handed over yet.
            DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(100)) { [self] in
                client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost))
            }
        } else {
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    override func stopLoading() {}
}

final class ProgressLog: @unchecked Sendable {
    private let lock = NSLock()
    private var reports: [(done: Int64, total: Int64)] = []

    func append(_ done: Int64, _ total: Int64) {
        lock.withLock { reports.append((done, total)) }
    }

    var all: [(done: Int64, total: Int64)] { lock.withLock { reports } }
    var last: (Int64, Int64)? { lock.withLock { reports.last.map { ($0.done, $0.total) } } }
}
```

`LiveHuggingFaceTests.swift`:

```swift
import Foundation
import Testing
@testable import ModelStore

/// Downloads real files from Hugging Face, so these run only when asked:
///
///     HF_LIVE_TESTS=1 scripts/test-engines.sh --filter LiveHuggingFaceTests
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["HF_LIVE_TESTS"] != nil, "set HF_LIVE_TESTS=1"))
struct LiveHuggingFaceTests {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("LiveHuggingFaceTests-\(UUID().uuidString)")

    @Test func downloadsAndVerifiesTheSmallKokoroFile() async throws {
        let tokens = try #require(ModelCatalog.kokoro.files.first { $0.name == "tokens.txt" })
        let pack = ModelPack(id: "tokens", files: [tokens])
        let store = ModelStore(directory: directory)
        try await store.download(pack)
        #expect(await store.isReady(pack))
    }

    @Test func anInterruptedDownloadResumesThroughHuggingFaceRedirects() async throws {
        let voices = try #require(ModelCatalog.kokoro.files.first { $0.name == "voices.bin" })  // 28 MB
        let pack = ModelPack(id: "voices", files: [voices])
        let store = ModelStore(directory: directory)
        let part = directory.appendingPathComponent("voices.bin.part")

        let first = Task { try await store.download(pack) }
        while fileSize(part) < 5_000_000 {
            try await Task.sleep(for: .milliseconds(20))
        }
        first.cancel()
        _ = await first.result
        let kept = fileSize(part)
        #expect(kept >= 5_000_000 && kept < voices.size)

        let firstReport = FirstValue()
        try await store.download(pack) { done, _ in firstReport.set(done) }
        // Resumed, not restarted: the first report already counts what was kept.
        #expect(try #require(firstReport.value) >= kept)
        #expect(await store.isReady(pack))
    }

    private func fileSize(_ url: URL) -> Int64 {
        ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.int64Value ?? 0
    }
}

private final class FirstValue: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Int64?

    func set(_ value: Int64) {
        lock.withLock { if stored == nil { stored = value } }
    }

    var value: Int64? { lock.withLock { stored } }
}
```

- [ ] **Step 3: Run them and confirm they fail**

Run: `scripts/test-engines.sh --filter ModelStoreTests`
Expected: a build failure, because the `ModelStore` target has no sources yet.

- [ ] **Step 4: Write `ModelFile.swift`**

```swift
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
    public let id: String
    public let files: [ModelFile]

    public init(id: String, files: [ModelFile]) {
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
```

- [ ] **Step 5: Write `ModelStore.swift`**

```swift
import CryptoKit
import Foundation

public enum ModelStoreError: Error, Equatable {
    /// The volume lacks room for the rest of the download plus a safety margin.
    case notEnoughSpace(needed: Int64, available: Int64)
    /// The server answered with something other than 200 or 206.
    case badStatus(Int)
    /// The finished file isn't the pinned size.
    case wrongSize(file: String, expected: Int64, actual: Int64)
    /// The finished file's SHA-256 isn't the pinned one.
    case wrongHash(file: String)
}

/// Downloads, verifies and locates model files in one directory: the app's
/// Application Support/Models.
///
/// - **Resuming:** a file is written to "<name>.part". After an interruption,
///   even one that spans app launches, the download continues with an HTTP range
///   request.
/// - **Verification:** nothing counts as ready until its size and SHA-256 match
///   the pinned values. sherpa-onnx kills the process on a bad model file instead
///   of throwing, so this check matters. A "<name>.sha256" marker records a passed
///   check, so launches don't re-hash gigabytes.
/// - **Backup:** the directory is excluded from backup.
public actor ModelStore {
    public nonisolated let directory: URL
    private let session: URLSession
    private let availableSpace: @Sendable (URL) throws -> Int64

    /// Kept free on top of the download itself.
    public static let spaceMargin: Int64 = 256 * 1024 * 1024

    public init(
        directory: URL,
        configuration: URLSessionConfiguration = .default,
        availableSpace: @escaping @Sendable (URL) throws -> Int64 = ModelStore.volumeAvailableSpace
    ) {
        self.directory = directory
        self.session = URLSession(configuration: configuration)
        self.availableSpace = availableSpace
    }

    /// Where a file lives once it's downloaded.
    public nonisolated func location(of file: ModelFile) -> URL {
        directory.appendingPathComponent(file.name)
    }

    /// True when every file is present at its pinned size and has passed the hash check.
    public func isReady(_ pack: ModelPack) -> Bool {
        pack.files.allSatisfy(isVerified)
    }

    /// Downloads and verifies whatever the pack is missing, resuming partial files.
    /// `progress` receives the pack's bytes on disk so far and its total size.
    public func download(
        _ pack: ModelPack,
        progress: @escaping @Sendable (_ done: Int64, _ total: Int64) -> Void = { _, _ in }
    ) async throws {
        try prepareDirectory()
        let pending = pack.files.filter { !isVerified($0) }
        let needed = pending.reduce(0) { $0 + $1.size - min(partialSize(of: $1), $1.size) }
        let available = try availableSpace(directory)
        guard needed + Self.spaceMargin <= available else {
            throw ModelStoreError.notEnoughSpace(needed: needed + Self.spaceMargin, available: available)
        }

        var finished = pack.files.filter(isVerified).reduce(0) { $0 + $1.size }
        for file in pending {
            let before = finished
            try await fetch(file) { onDisk in progress(before + onDisk, pack.totalSize) }
            try verify(file)
            finished += file.size
            progress(finished, pack.totalSize)
        }
    }

    /// Removes the pack's files, partial downloads and markers.
    public func delete(_ pack: ModelPack) throws {
        for file in pack.files {
            for url in [location(of: file), partURL(of: file), markerURL(of: file)]
            where FileManager.default.fileExists(atPath: url.path) {
                try FileManager.default.removeItem(at: url)
            }
        }
    }

    /// The space left for important data on the volume holding `url`.
    public static let volumeAvailableSpace: @Sendable (URL) throws -> Int64 = { url in
        let values = try url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values.volumeAvailableCapacityForImportantUsage ?? 0
    }

    private func fetch(_ file: ModelFile, progress: @escaping @Sendable (Int64) -> Void) async throws {
        let part = partURL(of: file)
        var offset = partialSize(of: file)
        if offset > file.size {
            try FileManager.default.removeItem(at: part)
            offset = 0
        }
        if offset < file.size {
            try await FileDownload.run(from: file.url, appendingTo: part, offset: offset, session: session, progress: progress)
        }
        let destination = location(of: file)
        if FileManager.default.fileExists(atPath: destination.path) {
            try FileManager.default.removeItem(at: destination)
        }
        try FileManager.default.moveItem(at: part, to: destination)
    }

    /// Checks size and hash. A file that fails is deleted, so the next attempt starts clean.
    private func verify(_ file: ModelFile) throws {
        let url = location(of: file)
        let size = Self.size(of: url) ?? 0
        guard size == file.size else {
            try? FileManager.default.removeItem(at: url)
            throw ModelStoreError.wrongSize(file: file.name, expected: file.size, actual: size)
        }
        guard try Self.sha256(of: url) == file.sha256 else {
            try? FileManager.default.removeItem(at: url)
            throw ModelStoreError.wrongHash(file: file.name)
        }
        try Data(file.sha256.utf8).write(to: markerURL(of: file), options: .atomic)
    }

    private func isVerified(_ file: ModelFile) -> Bool {
        Self.size(of: location(of: file)) == file.size
            && (try? String(contentsOf: markerURL(of: file), encoding: .utf8)) == file.sha256
    }

    private func prepareDirectory() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var url = directory
        try url.setResourceValues(values)
    }

    private func partialSize(of file: ModelFile) -> Int64 {
        Self.size(of: partURL(of: file)) ?? 0
    }

    private func partURL(of file: ModelFile) -> URL {
        directory.appendingPathComponent(file.name + ".part")
    }

    private func markerURL(of file: ModelFile) -> URL {
        directory.appendingPathComponent(file.name + ".sha256")
    }

    /// Nil when there's no file.
    private static func size(of url: URL) -> Int64? {
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        return (attributes?[.size] as? NSNumber)?.int64Value
    }

    static func sha256(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 4 * 1024 * 1024), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

/// One HTTP request whose body is appended to a file as it arrives.
final class FileDownload: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let handle: FileHandle
    private let progress: @Sendable (Int64) -> Void
    private let lock = NSLock()
    private var onDisk: Int64  // guarded by lock
    private var failure: (any Error)?  // guarded by lock
    private var continuation: CheckedContinuation<Void, any Error>?  // guarded by lock

    private init(handle: FileHandle, onDisk: Int64, progress: @escaping @Sendable (Int64) -> Void) {
        self.handle = handle
        self.onDisk = onDisk
        self.progress = progress
    }

    /// Requests `url` from byte `offset` and appends the body to `part`. A server
    /// that ignores the range sends the whole file, and the part starts over.
    static func run(
        from url: URL,
        appendingTo part: URL,
        offset: Int64,
        session: URLSession,
        progress: @escaping @Sendable (Int64) -> Void
    ) async throws {
        if !FileManager.default.fileExists(atPath: part.path) {
            FileManager.default.createFile(atPath: part.path, contents: nil)
        }
        let handle = try FileHandle(forWritingTo: part)
        defer { try? handle.close() }
        try handle.seek(toOffset: UInt64(offset))

        var request = URLRequest(url: url)
        if offset > 0 {
            request.setValue("bytes=\(offset)-", forHTTPHeaderField: "Range")
        }
        let download = FileDownload(handle: handle, onDisk: offset, progress: progress)
        let task = session.dataTask(with: request)
        task.delegate = download
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                download.lock.withLock { download.continuation = continuation }
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        switch status {
        case 206:
            completionHandler(.allow)
        case 200:
            do {
                try handle.truncate(atOffset: 0)
                lock.withLock { onDisk = 0 }
                completionHandler(.allow)
            } catch {
                lock.withLock { failure = error }
                completionHandler(.cancel)
            }
        default:
            lock.withLock { failure = ModelStoreError.badStatus(status) }
            completionHandler(.cancel)
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        do {
            try handle.write(contentsOf: data)
            progress(lock.withLock {
                onDisk += Int64(data.count)
                return onDisk
            })
        } catch {
            lock.withLock { failure = error }
            dataTask.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        let (continuation, failure) = lock.withLock {
            defer { self.continuation = nil }
            return (self.continuation, self.failure ?? error)
        }
        if let failure {
            continuation?.resume(throwing: failure)
        } else {
            continuation?.resume()
        }
    }
}
```

- [ ] **Step 6: Run the tests**

Run: `scripts/test-engines.sh`
Expected: 43 tests.
- 38 pass, including the 13 `ModelStoreTests`, which take about 2 s.
- 5 are skipped: the 3 real-model tests and the 2 live tests.

- [ ] **Step 7: Run the live tests once**

Run: `HF_LIVE_TESTS=1 scripts/test-engines.sh --filter LiveHuggingFaceTests`
Expected: 2 tests pass in about 10 s. `anInterruptedDownloadResumesThroughHuggingFaceRedirects` stops a download after 5 MB and resumes it.

- [ ] **Step 8: Commit**

```bash
git add TranslatorEngines
git commit -m "Add ModelStore: pinned, resumable, verified model downloads"
```

---

### Task 2: One Kokoro fetch script for the harness and the app

The app bundles `Vendor/espeak-ng-data/`, which is git-ignored, as a folder reference. `tools/mac-eval/fetch-kokoro.sh` already fetches exactly those 355 files from the pinned revision and verifies each one. It moves to `scripts/`, so the app build and the Mac harness share it.

**Files:**
- Move: `tools/mac-eval/fetch-kokoro.sh` → `scripts/fetch-kokoro.sh`
- Modify: `tools/mac-eval/README.md`
- Modify: `.gitignore`
- Modify: `docs/superpowers/specs/2026-10-18-ios-on-device-translator-design.md`

- [ ] **Step 1: Move the script**

Run: `git mv tools/mac-eval/fetch-kokoro.sh scripts/fetch-kokoro.sh`

- [ ] **Step 2: Point the harness README at it.** In `tools/mac-eval/README.md`, replace

```
- **Kokoro:** `./fetch-kokoro.sh <dir>` downloads and verifies the pinned files.
```

with

```
- **Kokoro:** `../../scripts/fetch-kokoro.sh <dir>` downloads and verifies the pinned files.
```

- [ ] **Step 3: Update the `.gitignore` comment.** Replace

```
# Vendored binaries (fetched by scripts/fetch-vendor.sh)
```

with

```
# Kokoro's espeak-ng data, bundled into the app (scripts/fetch-kokoro.sh Vendor --espeak-only)
```

- [ ] **Step 4: Update the spec.** In `docs/superpowers/specs/2026-10-18-ios-on-device-translator-design.md`:
  - Replace `fetch-espeak-data.sh` with `fetch-kokoro.sh` in the section 3 file tree.
  - Replace "It's fetched at build time by `scripts/fetch-espeak-data.sh` from the same pinned Kokoro repo." with "It's fetched by `scripts/fetch-kokoro.sh Vendor --espeak-only` from the same pinned Kokoro repo."

  Then check that nothing still mentions the old names. The plans are excluded because they quote them:

  Run: `grep -rn "fetch-espeak-data\|fetch-vendor" --exclude-dir=.build --exclude-dir=plans . || echo clean`
  Expected: `clean`

- [ ] **Step 5: Fetch the data once to check the script from its new place**

Run: `scripts/fetch-kokoro.sh Vendor --espeak-only && find Vendor/espeak-ng-data -type f | wc -l && git status --short`
Expected:
- the script prints `Kokoro files ready in Vendor (355 espeak-ng-data files)`;
- the count is `355`;
- `git status` shows only the four changes from Steps 1–4, because `Vendor/` is ignored.

- [ ] **Step 6: Commit**

```bash
git add -A scripts tools/mac-eval .gitignore docs/superpowers/specs/2026-10-18-ios-on-device-translator-design.md
git commit -m "Share one Kokoro fetch script between the harness and the app"
```

---

## Done when

- `scripts/test-engines.sh` passes 38 tests with 5 skipped, and the live tests pass with `HF_LIVE_TESTS=1`.
- `scripts/fetch-kokoro.sh Vendor --espeak-only` fills `Vendor/espeak-ng-data` with 355 files.
- There is no remote, and the commit messages have no attribution lines.
