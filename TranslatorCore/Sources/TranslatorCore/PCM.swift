public enum PCM {
    /// Root-mean-square loudness of 16-bit PCM, normalized so 1.0 is full scale.
    /// Same formula as the web UI's computeRms.
    public static func rms(_ samples: some Collection<Int16>) -> Double {
        guard !samples.isEmpty else { return 0 }
        var sumSquares = 0.0
        for sample in samples {
            let normalized = Double(sample) / 32768
            sumSquares += normalized * normalized
        }
        return (sumSquares / Double(samples.count)).squareRoot()
    }

    /// The same for Float32 PCM in -1...1, such as Kokoro's output, for the
    /// visualizer's playback level.
    public static func rms(_ samples: some Collection<Float>) -> Double {
        guard !samples.isEmpty else { return 0 }
        var sumSquares = 0.0
        for sample in samples {
            sumSquares += Double(sample) * Double(sample)
        }
        return (sumSquares / Double(samples.count)).squareRoot()
    }
}
