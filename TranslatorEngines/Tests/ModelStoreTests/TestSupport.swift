import CryptoKit
import Foundation
@testable import ModelStore

/// A "<prefix>-<UUID>" directory under the temp dir, removed when the test that
/// made it ends: Swift Testing makes a suite instance per test and drops it
/// afterwards, and this goes with it.
///
/// The temp dir is $TMPDIR when it's set, so a run can be pointed at a private
/// one and checked for leftovers. Foundation's `temporaryDirectory` ignores
/// $TMPDIR on macOS 26 and always gives the system's.
final class TemporaryDirectory: Sendable {
    let url: URL

    init(_ prefix: String) {
        let base = ProcessInfo.processInfo.environment["TMPDIR"].map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? FileManager.default.temporaryDirectory
        url = base.appendingPathComponent("\(prefix)-\(UUID().uuidString)")
    }

    deinit {
        try? FileManager.default.removeItem(at: url)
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

/// Whether the suites that load Gemma or Kokoro are skipped in this run.
let modelSuitesAreOff = ["GEMMA_MODEL", "KOKORO_DIR"].allSatisfy { ProcessInfo.processInfo.environment[$0] == nil }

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
        var status: Int?
        /// Sends this many bytes, then waits for `resume` to open before going on.
        var pauseAfter: Int?
        var resume: Latch?
        /// Drops the connection when resumed, instead of sending the rest.
        var failsWhenResumed = false
        /// Answers every range request from this offset, whatever was asked for.
        var rangeStart: Int?
        /// The total its Content-Range headers give, instead of the body's size.
        var reportedTotal: Int?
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
        status: Int? = nil,
        pauseAfter: Int? = nil,
        until resume: Latch? = nil,
        thenFail failsWhenResumed: Bool = false
    ) -> (ModelFile, Data) {
        var body = Data(count: bytes)
        body.withUnsafeMutableBytes { arc4random_buf($0.baseAddress, bytes) }
        let url = URL(string: "https://stub.test/\(UUID().uuidString)/\(name)")!
        serve(url, Behavior(
            body: body, honorsRange: honorsRange, status: status,
            pauseAfter: pauseAfter, resume: resume, failsWhenResumed: failsWhenResumed
        ))
        let hash = SHA256.hash(data: body).map { String(format: "%02x", $0) }.joined()
        return (ModelFile(name: name, url: url, size: Int64(bytes), sha256: hash), body)
    }

    static func serve(_ url: URL, body: Data) {
        serve(url, Behavior(body: body))
    }

    static func serve(_ url: URL, _ behavior: Behavior) {
        lock.withLock { behaviors[url] = behavior }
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
        let asked = behavior.honorsRange ? request.value(forHTTPHeaderField: "Range").flatMap(Self.rangeStart) : nil
        let start = asked.map { behavior.rangeStart ?? $0 }
        let body = start.map { behavior.body.subdata(in: $0..<behavior.body.count) } ?? behavior.body
        let status = behavior.status ?? (start == nil ? 200 : 206)
        let headers = start.map {
            ["Content-Range": "bytes \($0)-\(behavior.body.count - 1)/\(behavior.reportedTotal ?? behavior.body.count)"]
        }
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        guard status < 400 else {
            finish()
            return
        }
        guard let pauseAfter = behavior.pauseAfter, let resume = behavior.resume else {
            send(body, from: 0, upTo: body.count)
            finish()
            return
        }
        send(body, from: 0, upTo: min(pauseAfter, body.count))
        resume.whenOpen { [self] in
            DispatchQueue.global().async { [self] in
                if behavior.failsWhenResumed {
                    fail()
                } else {
                    send(body, from: min(pauseAfter, body.count), upTo: body.count)
                    finish()
                }
            }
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

    private func finish() {
        guard !stopped else { return }
        client?.urlProtocolDidFinishLoading(self)
    }

    private func fail() {
        guard !stopped else { return }
        client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost))
    }
}

/// A clock that moves only when told to.
final class FakeClock: @unchecked Sendable {
    private let lock = NSLock()
    private var instant = ContinuousClock.now  // guarded by lock

    func read() -> ContinuousClock.Instant {
        lock.withLock { instant }
    }

    func advance(by duration: Duration) {
        lock.withLock { instant += duration }
    }
}

final class ProgressLog: @unchecked Sendable {
    private let lock = NSLock()
    private var reports: [DownloadProgress] = []  // guarded by lock

    func append(_ progress: DownloadProgress) {
        lock.withLock { reports.append(progress) }
    }

    var all: [DownloadProgress] { lock.withLock { reports } }

    /// The bytes done in each `.downloading` report.
    var downloaded: [Int64] {
        all.compactMap { if case let .downloading(done, _) = $0 { done } else { nil } }
    }

    var totals: [Int64] {
        all.compactMap { if case let .downloading(_, total) = $0 { total } else { nil } }
    }
}
