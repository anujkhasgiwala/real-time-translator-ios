import Foundation
import Testing
@testable import ModelStore

/// Downloads real files from Hugging Face, so these run only when asked:
///
///     HF_LIVE_TESTS=1 scripts/test-engines.sh --filter LiveHuggingFaceTests
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["HF_LIVE_TESTS"] != nil, "set HF_LIVE_TESTS=1"))
struct LiveHuggingFaceTests {
    private let temporary = TemporaryDirectory("LiveHuggingFaceTests")
    var directory: URL { temporary.url }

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
        // Offline, the part never grows, so give up rather than wait forever.
        let deadline = ContinuousClock.now + .seconds(60)
        while size(of: part) < 5_000_000 {
            guard ContinuousClock.now < deadline else {
                first.cancel()
                Issue.record("voices.bin didn't reach 5 MB in 60 s: \(await first.result)")
                return
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        first.cancel()
        _ = await first.result
        let kept = size(of: part)
        #expect(kept >= 5_000_000 && kept < voices.size)

        let reports = ProgressLog()
        try await store.download(pack) { reports.append($0) }
        // Resumed, not restarted: the CDN's Content-Range continued the part, so the
        // bytes never fell back below what was kept.
        #expect(try #require(reports.downloaded.first) >= kept)
        #expect(reports.downloaded.allSatisfy { $0 >= kept })
        #expect(reports.downloaded.last == voices.size)
        #expect(await store.isReady(pack))
    }
}
