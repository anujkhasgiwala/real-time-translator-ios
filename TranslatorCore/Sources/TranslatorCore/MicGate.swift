/// Half-duplex: keeps the mic closed while the phone speaks and for a short tail
/// after, so the phone never translates its own voice. The player reports each
/// speech buffer it schedules and each one that finishes; the capture side asks
/// before it uses a mic chunk.
public struct MicGate: Sendable {
    /// How long the mic stays closed after the last buffer finishes, since the
    /// room's echo outlasts the playback a little.
    public let tail: Duration
    private var buffersPlaying = 0
    private var closedUntil: ContinuousClock.Instant?

    public init(tail: Duration = .milliseconds(250)) {
        precondition(tail >= .zero, "tail must not be negative")
        self.tail = tail
    }

    /// True from the first scheduled buffer until the last one finishes: the
    /// "Speaking" status.
    public var isSpeaking: Bool { buffersPlaying > 0 }

    /// Records a buffer scheduled for playback. Returns true when it starts the
    /// phone speaking, which is where a phrase being captured has to end.
    public mutating func bufferScheduled() -> Bool {
        buffersPlaying += 1
        return buffersPlaying == 1
    }

    /// Records a buffer that finished playing at `time`. A completion with nothing
    /// playing, such as one that arrives after the player was reset, is ignored.
    public mutating func bufferFinished(at time: ContinuousClock.Instant) {
        guard buffersPlaying > 0 else { return }
        buffersPlaying -= 1
        if buffersPlaying == 0 {
            closedUntil = time + tail
        }
    }

    /// Whether a mic chunk captured at `time` may be used.
    public func admits(at time: ContinuousClock.Instant) -> Bool {
        guard buffersPlaying == 0 else { return false }
        guard let closedUntil else { return true }
        return time >= closedUntil
    }
}
