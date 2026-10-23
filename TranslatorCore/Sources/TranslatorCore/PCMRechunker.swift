/// Cuts PCM that arrives in blocks of any size into chunks of `chunkSize` samples.
/// AVAudioConverter doesn't return a fixed frame count, and `PhraseSegmenter` only
/// reproduces the web UI's decisions on 100 ms chunks.
///
/// What's left over goes out at once as a short chunk when it's at least
/// `minimumChunkSize`. The converter turns each 100 ms block of the mic into a few samples
/// short of 100 ms, holding the rest back for the next block, so exact chunks would each
/// wait for the next block, 100 ms later.
public struct PCMRechunker: Sendable {
    public let chunkSize: Int
    public let minimumChunkSize: Int
    private var pending: [Int16] = []

    /// - Parameter minimumChunkSize: the shortest leftover that goes out without waiting.
    ///   Nil, or `chunkSize`, sends only whole chunks.
    public init(chunkSize: Int, minimumChunkSize: Int? = nil) {
        precondition(chunkSize > 0, "chunkSize must be positive")
        self.chunkSize = chunkSize
        self.minimumChunkSize = min(max(minimumChunkSize ?? chunkSize, 1), chunkSize)
    }

    /// Samples held back until they fill a chunk.
    public var pendingCount: Int { pending.count }

    /// Adds `samples` and returns every chunk they complete, oldest first.
    public mutating func append(_ samples: some Collection<Int16>) -> [[Int16]] {
        pending.append(contentsOf: samples)
        let whole = pending.count / chunkSize * chunkSize
        var chunks = stride(from: 0, to: whole, by: chunkSize).map { Array(pending[$0..<$0 + chunkSize]) }
        pending.removeFirst(whole)
        if pending.count >= minimumChunkSize {
            chunks.append(pending)
            pending.removeAll()
        }
        return chunks
    }

    /// Drops the samples held back.
    public mutating func reset() {
        pending.removeAll()
    }
}
