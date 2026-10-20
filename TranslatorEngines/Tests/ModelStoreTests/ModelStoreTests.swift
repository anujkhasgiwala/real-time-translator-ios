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
        let (file, body) = StubServer.file("model.bin", failAfter: 120_000)
        let pack = ModelPack(id: "test", files: [file])
        let store = makeStore()

        await #expect(throws: URLError.self) { try await store.download(pack) }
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
        try await store.download(pack) { done, total in reports.append(done, total) }

        #expect(StubServer.requests(for: first.url).count == 1)  // not fetched again
        let last = try #require(reports.last)
        #expect(last.0 == pack.totalSize && last.1 == pack.totalSize)
        #expect(reports.all.allSatisfy { $0.done >= first.size && $0.done <= pack.totalSize })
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
                #expect(file.url.path.contains("/resolve/"))
                #expect(file.sha256.count == 64 && file.sha256 == file.sha256.lowercased())
                #expect(file.url.lastPathComponent == file.name)
            }
        }
        #expect(ModelCatalog.kokoro.files.map(\.name) == ["model.onnx", "voices.bin", "tokens.txt"])
    }

    /// Synchronous on purpose: memory that's only freed when the job ends shows up
    /// as growth here.
    @Test func hashingAFileDoesNotHoldItInMemory() throws {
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

    @Test func aRequestInACancelledTaskEndsWithCancellationError() async throws {
        let (file, _) = StubServer.file("model.bin")
        let part = part(of: file, in: ModelPack(id: "test", files: [file]))
        try write(Data(), to: part)
        let session = stubSession()

        // Repeated, because URLSession can finish such a task before it's waited for.
        for _ in 0..<20 {
            let request = Task {
                withUnsafeCurrentTask { $0?.cancel() }
                try await FileDownload.run(from: file.url, appendingTo: part, offset: 0, session: session) { _ in }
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
            try await FileDownload.run(from: file.url, appendingTo: part, offset: 0, session: session) { _ in }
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

/// The file's size, or 0 when there's no file.
func size(of url: URL) -> Int64 {
    ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.int64Value ?? 0
}

struct TimedOut: Error {}

/// Polls `condition` until it holds, and fails after 5 seconds.
func eventually(_ condition: () async throws -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(5)
    while try await !condition() {
        guard ContinuousClock.now < deadline else { throw TimedOut() }
        try await Task.sleep(for: .milliseconds(2))
    }
}

/// Opens once. Actions added before then run when it opens; later ones run at once.
final class Latch: @unchecked Sendable {
    private let lock = NSLock()
    private var isOpen = false  // guarded by lock
    private var actions: [@Sendable () -> Void] = []  // guarded by lock

    func open() {
        let pending: [@Sendable () -> Void] = lock.withLock {
            defer { isOpen = true; actions = [] }
            return isOpen ? [] : actions
        }
        pending.forEach { $0() }
    }

    func whenOpen(_ action: @escaping @Sendable () -> Void) {
        let now = lock.withLock {
            if !isOpen { actions.append(action) }
            return isOpen
        }
        if now { action() }
    }
}

/// The process's physical footprint: the figure iOS holds against an app's memory limit.
func physicalFootprint() -> Int64 {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.stride / MemoryLayout<integer_t>.stride)
    let status = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
            task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
        }
    }
    precondition(status == KERN_SUCCESS, "task_info failed: \(status)")
    return Int64(info.phys_footprint)
}

/// Serves canned files on a fake host, with Range support and scripted failures.
final class StubServer: URLProtocol, @unchecked Sendable {
    struct Behavior: Sendable {
        var body: Data
        var honorsRange = true
        var failAfter: Int?
        var status: Int?
        /// Sends this many bytes, then waits for `resume` to open before going on.
        var pauseAfter: Int?
        var resume: Latch?
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var behaviors: [URL: Behavior] = [:]
    nonisolated(unsafe) private static var log: [URLRequest] = []

    private let stateLock = NSLock()
    private var isStopped = false  // guarded by stateLock

    /// A random file served at a unique URL, and the ModelFile that pins it.
    static func file(
        _ name: String,
        bytes: Int = 300_000,
        honorsRange: Bool = true,
        failAfter: Int? = nil,
        status: Int? = nil,
        pauseAfter: Int? = nil,
        until resume: Latch? = nil
    ) -> (ModelFile, Data) {
        let body = Data((0..<bytes).map { _ in UInt8.random(in: 0...255) })
        let url = URL(string: "https://stub.test/\(UUID().uuidString)/\(name)")!
        let behavior = Behavior(
            body: body, honorsRange: honorsRange, failAfter: failAfter, status: status, pauseAfter: pauseAfter, resume: resume
        )
        lock.withLock { behaviors[url] = behavior }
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
        let start = behavior.honorsRange ? request.value(forHTTPHeaderField: "Range").flatMap(Self.rangeStart) : nil
        let body = start.map { behavior.body.subdata(in: $0..<behavior.body.count) } ?? behavior.body
        let status = behavior.status ?? (start == nil ? 200 : 206)
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        guard behavior.status.map({ $0 < 400 }) ?? true else {
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        let end = min(behavior.failAfter ?? body.count, body.count)
        if let pauseAfter = behavior.pauseAfter, let resume = behavior.resume {
            send(body, from: 0, upTo: min(pauseAfter, end))
            resume.whenOpen { [self] in
                DispatchQueue.global().async { [self] in
                    send(body, from: min(pauseAfter, end), upTo: end)
                    finish(failing: behavior.failAfter != nil)
                }
            }
        } else {
            send(body, from: 0, upTo: end)
            finish(failing: behavior.failAfter != nil)
        }
    }

    override func stopLoading() {
        stateLock.withLock { isStopped = true }
    }

    private var stopped: Bool { stateLock.withLock { isStopped } }

    /// The start of a "bytes=<start>-" range.
    private static func rangeStart(_ range: String) -> Int? {
        Int(range.dropFirst("bytes=".count).dropLast())
    }

    private func send(_ body: Data, from start: Int, upTo end: Int) {
        var offset = start
        while offset < end, !stopped {
            let next = min(offset + 64 * 1024, end)
            client?.urlProtocol(self, didLoad: body.subdata(in: offset..<next))
            offset = next
        }
    }

    private func finish(failing: Bool) {
        if failing {
            // Drop the connection a moment later, as a real network would. Failing at
            // once makes URLSession discard the bytes it hasn't handed over yet.
            DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(100)) { [self] in
                guard !stopped else { return }
                client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost))
            }
        } else if !stopped {
            client?.urlProtocolDidFinishLoading(self)
        }
    }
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
