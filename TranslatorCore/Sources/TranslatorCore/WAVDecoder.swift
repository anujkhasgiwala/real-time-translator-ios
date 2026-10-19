import Foundation

public enum WAVDecodeError: Error, Equatable {
    /// The data doesn't start with a RIFF/WAVE header.
    case notWAV
    /// No usable "fmt " chunk (missing, too short or cut off) before the "data" chunk,
    /// or no "data" chunk.
    case missingChunk(String)
    /// Anything other than 16-bit mono integer PCM at 1 Hz to 384 kHz.
    case unsupportedFormat(String)
}

/// Reads 16-bit mono PCM out of a RIFF/WAVE file: the reverse of WAVEncoder, for
/// files from other writers. It skips chunks it doesn't need; macOS `say`, which
/// made the test fixtures, puts a 4 KB "FLLR" chunk before the audio. Extensible-format
/// files (format tag 0xFFFE) are rejected, even when they hold plain PCM.
public enum WAVDecoder {
    /// Tolerates what real writers do: the RIFF size is ignored, a "data" size past the
    /// end of the file is cut to what's there, a trailing odd byte is dropped, and an
    /// empty "data" chunk gives no samples.
    public static func decode(_ data: Data) throws -> (samples: [Int16], sampleRate: Int) {
        let bytes = [UInt8](data)
        guard bytes.count >= 12, ascii(bytes, at: 0) == "RIFF", ascii(bytes, at: 8) == "WAVE" else {
            throw WAVDecodeError.notWAV
        }
        var format: (tag: UInt16, channels: UInt16, sampleRate: UInt32, bitsPerSample: UInt16)?
        var offset = 12
        while offset + 8 <= bytes.count {
            let id = ascii(bytes, at: offset)
            let size = Int(uint32(bytes, at: offset + 4))
            let body = offset + 8
            switch id {
            case "fmt ":
                guard size >= 16, body + 16 <= bytes.count else { throw WAVDecodeError.missingChunk("fmt ") }
                // Format tag (2 bytes), channels (2), sample rate (4), byte rate (4),
                // block align (2), bits per sample (2).
                format = (
                    tag: uint16(bytes, at: body),
                    channels: uint16(bytes, at: body + 2),
                    sampleRate: uint32(bytes, at: body + 4),
                    bitsPerSample: uint16(bytes, at: body + 14)
                )
            case "data":
                guard let format else { throw WAVDecodeError.missingChunk("fmt ") }
                guard format.tag == 1 else { throw WAVDecodeError.unsupportedFormat("format tag \(format.tag)") }
                guard format.channels == 1 else { throw WAVDecodeError.unsupportedFormat("\(format.channels) channels") }
                guard format.bitsPerSample == 16 else {
                    throw WAVDecodeError.unsupportedFormat("\(format.bitsPerSample)-bit samples")
                }
                // The pipeline and WAVEncoder need a positive rate that fits their arithmetic.
                guard (1...384_000).contains(format.sampleRate) else {
                    throw WAVDecodeError.unsupportedFormat("sample rate \(format.sampleRate)")
                }
                // Writers that stream can leave the size too large; read what's there.
                let end = min(body + size, bytes.count)
                let samples = stride(from: body, to: end - 1, by: 2).map { Int16(bitPattern: uint16(bytes, at: $0)) }
                return (samples, Int(format.sampleRate))
            default:
                break
            }
            offset = body + size + size % 2  // chunks are padded to an even size
        }
        throw WAVDecodeError.missingChunk(format == nil ? "fmt " : "data")
    }

    private static func ascii(_ bytes: [UInt8], at offset: Int) -> String {
        String(decoding: bytes[offset..<offset + 4], as: UTF8.self)
    }

    private static func uint16(_ bytes: [UInt8], at offset: Int) -> UInt16 {
        UInt16(bytes[offset]) | UInt16(bytes[offset + 1]) << 8
    }

    private static func uint32(_ bytes: [UInt8], at offset: Int) -> UInt32 {
        UInt32(uint16(bytes, at: offset)) | UInt32(uint16(bytes, at: offset + 2)) << 16
    }
}
