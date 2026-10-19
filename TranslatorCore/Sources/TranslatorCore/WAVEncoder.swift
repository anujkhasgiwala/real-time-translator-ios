import Foundation

/// Wraps 16-bit mono PCM in a 44-byte RIFF/WAVE header, the same layout as the
/// web UI's wavEncoder.
public enum WAVEncoder {
    public static func encode(_ samples: [Int16], sampleRate: Int) -> Data {
        let dataSize = samples.count * 2
        var data = Data(capacity: 44 + dataSize)
        data.append(contentsOf: Array("RIFF".utf8))
        data.appendLittleEndian(UInt32(36 + dataSize))
        data.append(contentsOf: Array("WAVE".utf8))
        data.append(contentsOf: Array("fmt ".utf8))
        data.appendLittleEndian(UInt32(16))              // fmt chunk size
        data.appendLittleEndian(UInt16(1))               // PCM
        data.appendLittleEndian(UInt16(1))               // mono
        data.appendLittleEndian(UInt32(sampleRate))
        data.appendLittleEndian(UInt32(sampleRate * 2))  // byte rate
        data.appendLittleEndian(UInt16(2))               // block align
        data.appendLittleEndian(UInt16(16))              // bits per sample
        data.append(contentsOf: Array("data".utf8))
        data.appendLittleEndian(UInt32(dataSize))
        // Apple platforms are little-endian, so the samples can be copied as-is.
        samples.withUnsafeBytes { data.append(contentsOf: $0) }
        return data
    }
}

extension Data {
    mutating func appendLittleEndian<T: FixedWidthInteger>(_ value: T) {
        // Qualified: inside a Data extension, a bare withUnsafeBytes means Data's own method.
        Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) }
    }
}
