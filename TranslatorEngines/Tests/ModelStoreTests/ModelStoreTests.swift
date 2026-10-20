import CryptoKit
import Foundation
import Testing
@testable import ModelStore

/// Several tests wait on paused stub responses, so the time limit turns a hang into
/// a failure instead of a `swift test` that never ends.
@Suite(.timeLimit(.minutes(1)))
struct ModelStoreTests {
    private let temporary = TemporaryDirectory("ModelStoreTests")
    var directory: URL { temporary.url }

    func makeStore(availableSpace: Int64? = .max) -> ModelStore {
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
        #expect(store.location(of: file, in: pack) == directory.appendingPathComponent("test/model.bin"))
        #expect(try Data(contentsOf: store.location(of: file, in: pack)) == body)
        #expect(!FileManager.default.fileExists(atPath: part(of: file, in: pack).path))
    }

    @Test func resumesAPartialFileWithARangeRequest() async throws {
        let (file, body) = StubServer.file("model.bin")
        let pack = ModelPack(id: "test", files: [file])
        try write(body.prefix(100_000), to: part(of: file, in: pack))

        let store = makeStore()
        try await store.download(pack)

        #expect(StubServer.requests(for: file.url).map { $0.value(forHTTPHeaderField: "Range") } == ["bytes=100000-"])
        #expect(try Data(contentsOf: store.location(of: file, in: pack)) == body)
    }

    @Test func startsOverWhenTheServerIgnoresTheRange() async throws {
        let (file, body) = StubServer.file("model.bin", honorsRange: false)
        let pack = ModelPack(id: "test", files: [file])
        try write(Data(repeating: 7, count: 100_000), to: part(of: file, in: pack))

        let store = makeStore()
        try await store.download(pack)

        #expect(try Data(contentsOf: store.location(of: file, in: pack)) == body)
    }

    @Test func anInterruptedDownloadKeepsWhatItGotAndResumesLater() async throws {
        let written = Latch()
        defer { written.open() }
        // Drops the connection after 120,000 bytes, once they're all in the part, so
        // the test doesn't depend on how URLSession hands them over.
        let (file, body) = StubServer.file("model.bin", pauseAfter: 120_000, until: written, thenFail: true)
        let pack = ModelPack(id: "test", files: [file])
        let store = makeStore()

        let download = Task { try await store.download(pack) }
        try await eventually { size(of: part(of: file, in: pack)) == 120_000 }
        written.open()
        await #expect(throws: URLError.self) { try await download.value }
        #expect(try Data(contentsOf: part(of: file, in: pack)) == body.prefix(120_000))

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
        #expect(!FileManager.default.fileExists(atPath: store.location(of: file, in: pack).path))
    }

    @Test func aShortResponseKeepsThePartAndTheRetryResumesFromIt() async throws {
        let (file, body) = StubServer.file("model.bin")
        StubServer.serve(file.url, body: body.prefix(100_000))  // ends cleanly, but early
        let pack = ModelPack(id: "test", files: [file])
        let store = makeStore()

        await #expect(throws: ModelStoreError.wrongSize(file: "model.bin", expected: file.size, actual: 100_000)) {
            try await store.download(pack)
        }
        #expect(size(of: part(of: file, in: pack)) == 100_000)
        #expect(!FileManager.default.fileExists(atPath: store.location(of: file, in: pack).path))

        StubServer.serve(file.url, body: body)
        try await store.download(pack)
        #expect(StubServer.requests(for: file.url).map { $0.value(forHTTPHeaderField: "Range") } == [nil, "bytes=100000-"])
        #expect(await store.isReady(pack))
    }

    @Test func aResponseLongerThanTheFileIsStoppedAndDiscarded() async throws {
        let paused = Latch()
        defer { paused.open() }
        let (file, body) = StubServer.file("model.bin")
        // Pauses only after more than the file: the download must stop by itself.
        StubServer.serve(file.url, .init(body: body + Data(count: 500_000), pauseAfter: body.count + 100_000, resume: paused))
        let pack = ModelPack(id: "test", files: [file])
        let store = makeStore()

        let error = await #expect(throws: ModelStoreError.self) { try await store.download(pack) }
        guard case let .wrongSize(name, expected, actual) = error else {
            Issue.record("expected wrongSize, got \(String(describing: error))")
            return
        }
        #expect(name == "model.bin" && expected == file.size && actual > file.size)
        #expect(!FileManager.default.fileExists(atPath: part(of: file, in: pack).path))
        #expect(await !store.isReady(pack))
    }

    @Test func aCompleteFileWithoutAMarkerIsVerifiedNotDownloadedAgain() async throws {
        let (file, body) = StubServer.file("model.bin")
        let pack = ModelPack(id: "test", files: [file])
        let store = makeStore(availableSpace: 0)  // nothing to download, so no room needed
        try write(body, to: store.location(of: file, in: pack))  // as a kill during hashing leaves it

        try await store.download(pack)

        #expect(StubServer.requests(for: file.url).isEmpty)
        #expect(await store.isReady(pack))
    }

    @Test func aCompleteFileWithoutAMarkerThatFailsItsHashIsDownloadedAgain() async throws {
        let (file, body) = StubServer.file("model.bin")
        let pack = ModelPack(id: "test", files: [file])
        let store = makeStore()
        try write(Data(repeating: 1, count: body.count), to: store.location(of: file, in: pack))

        try await store.download(pack)

        #expect(StubServer.requests(for: file.url).count == 1)
        #expect(try Data(contentsOf: store.location(of: file, in: pack)) == body)
        #expect(await store.isReady(pack))
    }

    @Test func aStaleMarkerWithADifferentFileIsNotTrusted() async throws {
        let (file, body) = StubServer.file("model.bin")
        let pack = ModelPack(id: "test", files: [file])
        let store = makeStore()
        try await store.download(pack)
        let location = store.location(of: file, in: pack)
        try write(body.prefix(1_000), to: location)  // a different file, under the old marker
        StubServer.serve(file.url, body: Data(repeating: 2, count: body.count))  // right size, wrong bytes

        await #expect(throws: ModelStoreError.wrongHash(file: "model.bin")) { try await store.download(pack) }

        // The marker went when the fetch started, so it vouches for nothing that comes later.
        #expect(!FileManager.default.fileExists(atPath: location.appendingPathExtension("sha256").path))
        try write(Data(repeating: 2, count: body.count), to: location)
        #expect(await !store.isReady(pack))
    }

    @Test func aMarkerNextToAFileWhoseSizeChangedIsNotTrusted() async throws {
        let (file, body) = StubServer.file("model.bin")
        let pack = ModelPack(id: "test", files: [file])
        let store = makeStore()
        try await store.download(pack)
        try write(body.prefix(1_000), to: store.location(of: file, in: pack))

        #expect(await !store.isReady(pack))
        try await store.download(pack)
        #expect(try Data(contentsOf: store.location(of: file, in: pack)) == body)
        #expect(await store.isReady(pack))
    }

    /// A server that sends some other part of the file than was asked for, or the
    /// size of some other file, can't be trusted to continue the partial one.
    @Test(arguments: [StubServer.Behavior(body: Data(), rangeStart: 50_000), .init(body: Data(), reportedTotal: 999_999)])
    func aRangeResponseThatDoesNotContinueThePartStartsOver(misreported: StubServer.Behavior) async throws {
        let (file, body) = StubServer.file("model.bin")
        var behavior = misreported
        behavior.body = body
        StubServer.serve(file.url, behavior)
        let pack = ModelPack(id: "test", files: [file])
        try write(body.prefix(100_000), to: part(of: file, in: pack))
        let store = makeStore()

        try await store.download(pack)

        #expect(StubServer.requests(for: file.url).map { $0.value(forHTTPHeaderField: "Range") } == ["bytes=100000-", nil])
        #expect(try Data(contentsOf: store.location(of: file, in: pack)) == body)
    }

    @Test func aPartAsBigAsTheFileIsVerifiedWithoutARequest() async throws {
        let (file, body) = StubServer.file("model.bin")
        let pack = ModelPack(id: "test", files: [file])
        try write(body, to: part(of: file, in: pack))
        let store = makeStore(availableSpace: 0)

        try await store.download(pack)

        #expect(StubServer.requests(for: file.url).isEmpty)
        #expect(await store.isReady(pack))
    }

    @Test func aPartBiggerThanTheFileIsDiscardedAndGetsNoSpaceCredit() async throws {
        let (file, body) = StubServer.file("model.bin")
        let pack = ModelPack(id: "test", files: [file])
        try write(body + Data(count: 1_000), to: part(of: file, in: pack))
        let needed = file.size + ModelStore.spaceMargin

        await #expect(throws: ModelStoreError.notEnoughSpace(needed: needed, available: needed - 1)) {
            try await makeStore(availableSpace: needed - 1).download(pack)
        }
        let store = makeStore(availableSpace: needed)
        try await store.download(pack)
        #expect(StubServer.requests(for: file.url).map { $0.value(forHTTPHeaderField: "Range") } == [nil])
        #expect(await store.isReady(pack))
    }

    @Test func theSpaceCheckCreditsPartialBytes() async throws {
        let (file, body) = StubServer.file("model.bin")
        let pack = ModelPack(id: "test", files: [file])
        try write(body.prefix(100_000), to: part(of: file, in: pack))
        let needed = file.size - 100_000 + ModelStore.spaceMargin

        await #expect(throws: ModelStoreError.notEnoughSpace(needed: needed, available: needed - 1)) {
            try await makeStore(availableSpace: needed - 1).download(pack)
        }
        let store = makeStore(availableSpace: needed)
        try await store.download(pack)
        #expect(await store.isReady(pack))
    }

    @Test func unknownFreeSpaceSkipsTheCheck() async throws {
        let (file, _) = StubServer.file("model.bin")
        let pack = ModelPack(id: "test", files: [file])
        let store = makeStore(availableSpace: nil)
        try await store.download(pack)
        #expect(await store.isReady(pack))
    }

    @Test func theVolumeReportsItsFreeSpace() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        #expect(try ModelStore.volumeAvailableSpace(directory).map { $0 > 0 } == true)
    }

    @Test(arguments: [
        ("bytes 0-9/10", ContentRange(start: 0, end: 9, total: 10)),
        ("bytes 100000-299999/300000", ContentRange(start: 100_000, end: 299_999, total: 300_000)),
        ("bytes 5-9/*", nil), ("bytes */10", nil), ("bytes 9-5/10", nil), ("bytes 9-10/10", nil),
        ("items 0-9/10", nil), ("bytes 0-9", nil), ("", nil),
    ])
    func contentRangeHeadersAreParsed(header: String, range: ContentRange?) {
        #expect(ContentRange(header) == range)
    }

    @Test func anErrorStatusIsReported() async throws {
        let (file, _) = StubServer.file("model.bin", status: 404)
        await #expect(throws: ModelStoreError.badStatus(404)) {
            try await makeStore().download(ModelPack(id: "test", files: [file]))
        }
    }

    @Test func aDownloadInACancelledTaskThrowsBeforeTouchingAnything() async throws {
        let (file, _) = StubServer.file("model.bin")
        let store = makeStore()
        let reports = ProgressLog()

        let download = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            try await store.download(ModelPack(id: "test", files: [file])) { reports.append($0) }
        }

        await #expect(throws: CancellationError.self) { try await download.value }
        #expect(!FileManager.default.fileExists(atPath: directory.path))
        #expect(reports.all.isEmpty)
        #expect(StubServer.requests(for: file.url).isEmpty)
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
        let pack = ModelPack(id: "test", files: [file])
        let store = makeStore()
        try write(body, to: store.location(of: file, in: pack))
        #expect(await !store.isReady(pack))
    }

    @Test func onlyMissingFilesAreFetchedAndProgressReachesTheTotal() async throws {
        let (first, _) = StubServer.file("a.bin")
        let (second, _) = StubServer.file("b.bin")
        let pack = ModelPack(id: "test", files: [first, second])
        let store = makeStore()
        try await store.download(ModelPack(id: "test", files: [first]))

        let reports = ProgressLog()
        try await store.download(pack) { reports.append($0) }

        #expect(StubServer.requests(for: first.url).count == 1)  // not fetched again
        #expect(reports.downloaded.first == first.size)
        #expect(reports.downloaded.last == pack.totalSize)
        #expect(reports.downloaded.allSatisfy { $0 >= first.size && $0 <= pack.totalSize })
        #expect(reports.totals.allSatisfy { $0 == pack.totalSize })
    }

    @Test func progressStartsFromTheBytesAlreadyOnDisk() async throws {
        let (file, body) = StubServer.file("model.bin")
        let pack = ModelPack(id: "test", files: [file])
        try write(body.prefix(100_000), to: part(of: file, in: pack))

        let reports = ProgressLog()
        try await makeStore().download(pack) { reports.append($0) }

        #expect(reports.all.first == .downloading(done: 100_000, total: file.size))
    }

    @Test func progressSaysWhenAFileIsBeingVerified() async throws {
        let (file, _) = StubServer.file("model.bin")
        let reports = ProgressLog()
        try await makeStore().download(ModelPack(id: "test", files: [file])) { reports.append($0) }

        #expect(reports.all.suffix(2) == [.downloading(done: file.size, total: file.size), .verifying(file: "model.bin")])
    }

    @Test func aFastDownloadIsReportedEachPercent() {
        let file = ModelFile(name: "model.bin", url: URL(string: "https://stub.test/model.bin")!, size: 1_000_000, sha256: "")
        let clock = FakeClock()  // never moves: the whole download in an instant
        let reports = ProgressLog()
        let progress = PackProgress(total: file.size, bytesOnDisk: ["model.bin": 0], now: clock.read, report: reports.append)

        progress.start()
        for kilobytes in 1...1_000 {
            progress.update(file, with: .onDisk(Int64(kilobytes) * 1_000))
        }

        // The start, then every 10 KB: the last of those is the end.
        #expect(reports.downloaded == [0] + (1...100).map { Int64($0) * 10_000 })
    }

    @Test func aSlowDownloadIsReportedEvery100Milliseconds() {
        let file = ModelFile(name: "model.bin", url: URL(string: "https://stub.test/model.bin")!, size: 100_000_000, sha256: "")
        let clock = FakeClock()
        let reports = ProgressLog()
        let progress = PackProgress(total: file.size, bytesOnDisk: ["model.bin": 0], now: clock.read, report: reports.append)

        progress.start()
        for kilobytes in 1...1_000 {  // 1 KB a millisecond: never 1% between reports
            clock.advance(by: .milliseconds(1))
            progress.update(file, with: .onDisk(Int64(kilobytes) * 1_000))
        }

        #expect(reports.downloaded == [0] + (1...10).map { Int64($0) * 100_000 })
    }

    @Test func aFileThatCompletesIsAlwaysReported() {
        let file = ModelFile(name: "model.bin", url: URL(string: "https://stub.test/model.bin")!, size: 1_000_000, sha256: "")
        let reports = ProgressLog()
        let progress = PackProgress(total: file.size, bytesOnDisk: ["model.bin": 0], now: FakeClock().read, report: reports.append)

        progress.start()
        progress.update(file, with: .onDisk(999_999))
        progress.update(file, with: .onDisk(1_000_000))  // under 1% after the last report, but complete
        progress.update(file, with: .verifying)

        #expect(reports.all == [
            .downloading(done: 0, total: 1_000_000),
            .downloading(done: 999_999, total: 1_000_000),
            .downloading(done: 1_000_000, total: 1_000_000),
            .verifying(file: "model.bin"),
        ])
    }

    @Test func errorsReadAsSentences() {
        let space = ModelStoreError.notEnoughSpace(needed: 3_000_000_000, available: 1_000_000_000).localizedDescription
        #expect(space.hasPrefix("There isn't enough free space."))
        #expect(space.contains(ByteCountFormatter.string(fromByteCount: 3_000_000_000, countStyle: .file)))
        #expect(space.contains(ByteCountFormatter.string(fromByteCount: 1_000_000_000, countStyle: .file)))
        #expect(ModelStoreError.badStatus(404).localizedDescription.hasSuffix("HTTP status 404."))
        let size = ModelStoreError.wrongSize(file: "model.onnx", expected: 325_560_556, actual: 1_000).localizedDescription
        #expect(size.hasPrefix("model.onnx came out at"))
        #expect(ModelStoreError.wrongHash(file: "voices.bin").localizedDescription.hasPrefix("voices.bin didn't match"))
    }

    @Test func packsKeepTheirFilesInTheirOwnFolders() async throws {
        let (english, _) = StubServer.file("tokens.txt")
        let (spanish, _) = StubServer.file("tokens.txt")
        let first = ModelPack(id: "first", files: [english])
        let second = ModelPack(id: "second", files: [spanish])
        let store = makeStore()

        try await store.download(first)
        try await store.download(second)
        #expect(await store.isReady(first))
        #expect(await store.isReady(second))

        try await store.delete(first)
        #expect(await !store.isReady(first))
        #expect(await store.isReady(second))
    }

    @Test func deleteRemovesThePacksFolder() async throws {
        let (file, body) = StubServer.file("model.bin")
        let pack = ModelPack(id: "test", files: [file])
        let store = makeStore()
        try await store.download(pack)
        try write(body.prefix(10), to: part(of: file, in: pack))
        try write(Data("cache".utf8), to: store.folder(for: pack).appendingPathComponent("litert-cache/x"))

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
                let pinned = revision(of: file)
                #expect(pinned.map(isLowercaseHex(digits: 40)) == true, "\(file.name) is at \(pinned ?? "no revision"), not a commit")
                #expect(isLowercaseHex(digits: 64)(file.sha256))
                #expect(file.url.lastPathComponent == file.name)
            }
        }
        #expect(ModelCatalog.kokoro.files.map(\.name) == ["model.onnx", "voices.bin", "tokens.txt"])
    }

    /// The script fetches the app's bundled espeak-ng data from the same Kokoro
    /// commit the app downloads its model from, and checks the model files it
    /// fetches against the same sizes and hashes.
    @Test func fetchKokoroPinsWhatTheCatalogPins() throws {
        let script = try String(contentsOf: repositoryRoot.appendingPathComponent("scripts/fetch-kokoro.sh"), encoding: .utf8)
        let lines = script.split(separator: "\n").map(String.init)
        let repo = try #require(lines.first { $0.hasPrefix("REPO=") }?.dropFirst("REPO=".count))
        let rev = try #require(lines.first { $0.hasPrefix("REV=") }?.dropFirst("REV=".count))

        for file in ModelCatalog.kokoro.files {
            #expect(file.url.absoluteString.hasPrefix("https://huggingface.co/\(repo)/resolve/"))
            #expect(revision(of: file) == String(rev))
        }

        // MODEL_FILES=(  then one "name size sha256" line per file, then )
        let start = try #require(lines.firstIndex { $0.hasPrefix("MODEL_FILES=(") })
        let entries = lines[(start + 1)...].prefix { $0 != ")" }.map {
            $0.trimmingCharacters(in: CharacterSet(charactersIn: " \""))
        }
        #expect(entries == ModelCatalog.kokoro.files.map { "\($0.name) \($0.size) \($0.sha256)" })
    }

    /// The commit in a "https://huggingface.co/<owner>/<repo>/resolve/<revision>/<path>" URL.
    private func revision(of file: ModelFile) -> String? {
        let components = file.url.pathComponents  // "/", owner, repo, "resolve", revision, path...
        guard components.count > 5, components[3] == "resolve" else { return nil }
        return components[4]
    }

    private func isLowercaseHex(digits: Int) -> (String) -> Bool {
        { $0.count == digits && $0.allSatisfy { "0123456789abcdef".contains($0) } }
    }

    private var repositoryRoot: URL {
        URL(fileURLWithPath: #filePath)  // TranslatorEngines/Tests/ModelStoreTests/ModelStoreTests.swift
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    /// Synchronous on purpose: memory that's only freed when the job ends shows up
    /// as growth here. The footprint is the whole process's, so the test is off when
    /// the model suites run: their loads, in parallel, add hundreds of megabytes.
    @Test(.enabled(if: modelSuitesAreOff, "GEMMA_MODEL or KOKORO_DIR is set, and model loads would show as growth"))
    func hashingAFileDoesNotHoldItInMemory() throws {
        let size = 256 * 1024 * 1024
        let url = try sparseFile(bytes: size)

        let before = physicalFootprint()
        let hash = try StoredFile.sha256(of: url)
        let growth = physicalFootprint() - before

        #expect(hash == sha256OfZeros(count: size))
        #expect(growth < 64 * 1024 * 1024, "hashing 256 MiB grew the footprint by \(growth / 1_048_576) MiB")
    }

    @Test func hashingStopsWhenCancelled() async throws {
        let url = try sparseFile(bytes: 64 * 1024 * 1024)
        let hashing = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try StoredFile.sha256(of: url)
        }
        await #expect(throws: CancellationError.self) { try await hashing.value }
    }

    @Test func concurrentDownloadsOfOneFileShareOneTransfer() async throws {
        let paused = Latch()
        defer { paused.open() }  // so a failing test doesn't leave the response hanging
        let (file, body) = StubServer.file("model.bin", pauseAfter: 100_000, until: paused)
        let pack = ModelPack(id: "test", files: [file])
        let store = makeStore()

        let first = Task { try await store.download(pack) }
        let second = Task { try await store.download(pack) }
        try await eventually { await store.waitingCallers(for: file, in: pack) == 2 }
        paused.open()

        try await first.value
        try await second.value
        #expect(StubServer.requests(for: file.url).count == 1)
        #expect(await store.isReady(pack))
        #expect(try Data(contentsOf: store.location(of: file, in: pack)) == body)
    }

    @Test func aCancelledCallerStopsWaitingWhileTheOtherFinishes() async throws {
        let paused = Latch()
        defer { paused.open() }
        let (file, _) = StubServer.file("model.bin", pauseAfter: 100_000, until: paused)
        let pack = ModelPack(id: "test", files: [file])
        let store = makeStore()

        let leaving = Task { try await store.download(pack) }
        let staying = Task { try await store.download(pack) }
        try await eventually { await store.waitingCallers(for: file, in: pack) == 2 }

        leaving.cancel()
        // The response is still paused, so this can only be the cancel.
        await #expect(throws: CancellationError.self) { try await leaving.value }
        paused.open()
        try await staying.value
        #expect(await store.isReady(pack))
        #expect(StubServer.requests(for: file.url).count == 1)
    }

    @Test func cancellingTheOnlyCallerStopsTheTransferAndTheNextCallResumesIt() async throws {
        let paused = Latch()
        defer { paused.open() }
        let (file, body) = StubServer.file("model.bin", pauseAfter: 100_000, until: paused)
        let pack = ModelPack(id: "test", files: [file])
        let store = makeStore()

        let first = Task { try await store.download(pack) }
        try await eventually { size(of: part(of: file, in: pack)) == 100_000 }
        first.cancel()
        await #expect(throws: CancellationError.self) { try await first.value }

        StubServer.serve(file.url, body: body)
        try await store.download(pack)

        #expect(StubServer.requests(for: file.url).map { $0.value(forHTTPHeaderField: "Range") } == [nil, "bytes=100000-"])
        #expect(await store.isReady(pack))
    }

    @Test func deleteDuringADownloadStopsItAndLeavesNoFiles() async throws {
        let paused = Latch()
        defer { paused.open() }
        let (file, _) = StubServer.file("model.bin", pauseAfter: 100_000, until: paused)
        let pack = ModelPack(id: "test", files: [file])
        let store = makeStore()
        let downloading = Task { try await store.download(pack) }
        try await eventually { size(of: part(of: file, in: pack)) == 100_000 }
        // Keeps the partial file readable once it's deleted, to catch writes to it.
        let deletedPart = try FileHandle(forReadingFrom: part(of: file, in: pack))
        defer { try? deletedPart.close() }

        try await store.delete(pack)

        await #expect(throws: CancellationError.self) { try await downloading.value }
        #expect(!FileManager.default.fileExists(atPath: store.folder(for: pack).path))
        paused.open()  // the rest of the body, were the request still running
        try await Task.sleep(for: .milliseconds(200))
        #expect(try deletedPart.seekToEnd() == 100_000)
        #expect(!FileManager.default.fileExists(atPath: store.folder(for: pack).path))
    }

    /// The folder belongs to the pack's id, so a delete through a pack value that
    /// lists other files still stops what's downloading into it.
    @Test func deleteStopsEveryTransferInThePacksFolderNotJustTheFilesItLists() async throws {
        let paused = Latch()
        defer { paused.open() }
        let (downloadingFile, _) = StubServer.file("a.bin", pauseAfter: 100_000, until: paused)
        let (listedFile, _) = StubServer.file("b.bin")
        let downloading = ModelPack(id: "same", files: [downloadingFile])
        let deleting = ModelPack(id: "same", files: [listedFile])
        let store = makeStore()
        let download = Task { try await store.download(downloading) }
        try await eventually { size(of: part(of: downloadingFile, in: downloading)) == 100_000 }
        let deletedPart = try FileHandle(forReadingFrom: part(of: downloadingFile, in: downloading))
        defer { try? deletedPart.close() }

        try await store.delete(deleting)

        await #expect(throws: CancellationError.self) { try await download.value }
        paused.open()  // the rest of a.bin, were its request still running
        try await Task.sleep(for: .milliseconds(200))
        #expect(try deletedPart.seekToEnd() == 100_000)
        #expect(!FileManager.default.fileExists(atPath: store.folder(for: deleting).path))
    }

    @Test func aRequestInACancelledTaskEndsWithCancellationError() async throws {
        let (file, _) = StubServer.file("model.bin")
        let part = part(of: file, in: ModelPack(id: "test", files: [file]))
        try write(Data(), to: part)
        let session = stubSession()

        // Repeated, because URLSession can finish such a task before it's waited for.
        for _ in 0..<20 {
            let request = Task {
                withUnsafeCurrentTask { $0?.cancel() }
                try await FileDownload.run(from: file.url, appendingTo: part, offset: 0, expectedSize: file.size, session: session) { _ in }
            }
            await #expect(throws: CancellationError.self) { try await request.value }
        }
    }

    @Test func aCancelledRequestEndsWithCancellationErrorNotURLError() async throws {
        let paused = Latch()
        defer { paused.open() }
        let (file, _) = StubServer.file("model.bin", pauseAfter: 100_000, until: paused)
        let part = part(of: file, in: ModelPack(id: "test", files: [file]))
        try write(Data(), to: part)
        let session = stubSession()

        let request = Task {
            try await FileDownload.run(from: file.url, appendingTo: part, offset: 0, expectedSize: file.size, session: session) { _ in }
        }
        try await eventually { size(of: part) == 100_000 }
        request.cancel()
        await #expect(throws: CancellationError.self) { try await request.value }
    }

    private func stubSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubServer.self]
        return URLSession(configuration: configuration)
    }

    /// The ".part" an interrupted download of the pack's file leaves.
    private func part(of file: ModelFile, in pack: ModelPack) -> URL {
        directory.appendingPathComponent(pack.id).appendingPathComponent(file.name + ".part")
    }

    /// Writes `data` to `url`, creating its folders.
    private func write(_ data: Data, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
    }

    /// A file of zeros that takes no disk space.
    private func sparseFile(bytes: Int) throws -> URL {
        let url = directory.appendingPathComponent("sparse.bin")
        try write(Data(), to: url)
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.truncate(atOffset: UInt64(bytes))
        return url
    }

    private func sha256OfZeros(count: Int) -> String {
        var hasher = SHA256()
        let mebibyte = Data(count: 1024 * 1024)
        for _ in 0..<(count / mebibyte.count) {
            hasher.update(data: mebibyte)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
