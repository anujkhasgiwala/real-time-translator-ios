import Testing
import TranslatorCore

@Suite struct PCMTests {
    @Test func silenceAndEmptyInputAreZero() {
        #expect(PCM.rms([Int16](repeating: 0, count: 100)) == 0)
        #expect(PCM.rms([Int16]()) == 0)
    }

    @Test func isNormalizedToFullScale() {
        #expect(PCM.rms([Int16](repeating: -32768, count: 10)) == 1.0)
        #expect(abs(PCM.rms([Int16](repeating: 16384, count: 10)) - 0.5) < 1e-9)
    }

    @Test func handlesAlternatingSignals() {
        #expect(abs(PCM.rms([3277, -3277, 3277, -3277] as [Int16]) - 0.1) < 1e-4)
    }
}
