import Foundation
import Testing
import TranslatorCore

@Suite struct WAVDecoderTests {
    @Test func readsBackWhatTheEncoderWrote() throws {
        let samples: [Int16] = [0, 1, -1, .max, .min, 1234]
        let decoded = try WAVDecoder.decode(WAVEncoder.encode(samples, sampleRate: 16_000))
        #expect(decoded.samples == samples)
        #expect(decoded.sampleRate == 16_000)
    }

    @Test func skipsUnknownChunksIncludingOddSizedOnes() throws {
        let wav = riff(pcmFormat() + chunk("FLLR", [7, 7, 7]) + chunk("data", [0x01, 0x00, 0xFE, 0xFF]))
        #expect(try WAVDecoder.decode(wav).samples == [1, -2])
    }

    @Test func readsTheMacOSSayFixtures() throws {
        // `say` puts a 4 KB "FLLR" chunk between "fmt " and "data".
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()  // TranslatorCoreTests
            .deletingLastPathComponent()  // Tests
            .deletingLastPathComponent()  // TranslatorCore
            .deletingLastPathComponent()  // repo root
            .appendingPathComponent("Fixtures/wav/en-01.wav")
        let decoded = try WAVDecoder.decode(Data(contentsOf: url))
        #expect(decoded.sampleRate == 16_000)
        #expect(decoded.samples.count > 8_000)  // "Nice to meet you." is longer than half a second
    }

    @Test func readsWhatIsThereWhenTheDataSizeIsTooLarge() throws {
        var data = chunk("data", [0x01, 0x00, 0xFE, 0xFF])
        data[4] = 100  // claims 100 bytes; only 4 follow
        #expect(try WAVDecoder.decode(riff(pcmFormat() + data)).samples == [1, -2])
    }

    @Test func rejectsDataThatIsNotWAV() {
        #expect(throws: WAVDecodeError.notWAV) { try WAVDecoder.decode(Data("not a wav file".utf8)) }
        #expect(throws: WAVDecodeError.notWAV) { try WAVDecoder.decode(Data()) }
    }

    @Test func rejectsFormatsOtherThan16BitMonoPCM() {
        let cases: [([UInt8], String)] = [
            (pcmFormat(channels: 2), "2 channels"),
            (pcmFormat(bitsPerSample: 8), "8-bit samples"),
            (pcmFormat(tag: 3, bitsPerSample: 32), "format tag 3"),
        ]
        for (format, reason) in cases {
            #expect(throws: WAVDecodeError.unsupportedFormat(reason)) {
                try WAVDecoder.decode(riff(format + chunk("data", [0, 0])))
            }
        }
    }

    @Test func reportsAMissingChunk() {
        #expect(throws: WAVDecodeError.missingChunk("data")) { try WAVDecoder.decode(riff(pcmFormat())) }
        #expect(throws: WAVDecodeError.missingChunk("fmt ")) { try WAVDecoder.decode(riff(chunk("data", [0, 0]))) }
    }
}

/// One RIFF chunk: id, little-endian size, body, and a pad byte if the body is odd.
private func chunk(_ id: String, _ body: [UInt8]) -> [UInt8] {
    Array(id.utf8) + littleEndian(UInt32(body.count)) + body + (body.count % 2 == 1 ? [0] : [])
}

private func pcmFormat(tag: UInt16 = 1, channels: UInt16 = 1, bitsPerSample: UInt16 = 16) -> [UInt8] {
    let sampleRate: UInt32 = 16_000
    let blockAlign = channels * bitsPerSample / 8
    return chunk("fmt ", littleEndian(tag) + littleEndian(channels) + littleEndian(sampleRate)
        + littleEndian(sampleRate * UInt32(blockAlign)) + littleEndian(blockAlign) + littleEndian(bitsPerSample))
}

private func riff(_ chunks: [UInt8]) -> Data {
    Data(Array("RIFF".utf8) + littleEndian(UInt32(4 + chunks.count)) + Array("WAVE".utf8) + chunks)
}

private func littleEndian<T: FixedWidthInteger>(_ value: T) -> [UInt8] {
    withUnsafeBytes(of: value.littleEndian) { Array($0) }
}
