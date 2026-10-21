/// Cuts PCM that arrives in blocks of any size into chunks of exactly `chunkSize`
/// samples. AVAudioConverter doesn't return a fixed frame count, and
/// `PhraseSegmenter` only reproduces the web UI's decisions on 100 ms chunks.
public struct PCMRechunker: Sendable {
    public let chunkSize: Int
    private var pending: [Int16] = []

    public init(chunkSize: Int) {
        precondition(chunkSize > 0, "chunkSize must be positive")
        self.chunkSize = chunkSize
    }

    /// Samples held back until they fill a chunk.
    public var pendingCount: Int { pending.count }

    /// Adds `samples` and returns every chunk they complete, oldest first.
    public mutating func append(_ samples: some Collection<Int16>) -> [[Int16]] {
        pending.append(contentsOf: samples)
        let whole = pending.count / chunkSize * chunkSize
        guard whole > 0 else { return [] }
        let chunks = stride(from: 0, to: whole, by: chunkSize).map { Array(pending[$0..<$0 + chunkSize]) }
        pending.removeFirst(whole)
        return chunks
    }

    /// Drops the samples held back.
    public mutating func reset() {
        pending.removeAll()
    }
}
