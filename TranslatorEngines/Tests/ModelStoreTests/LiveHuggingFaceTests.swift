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
        let part = store.location(of: voices, in: pack).appendingPathExtension("part")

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
