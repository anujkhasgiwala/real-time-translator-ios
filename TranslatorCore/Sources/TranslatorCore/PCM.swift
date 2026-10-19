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
}
