import Foundation

public enum ModelStoreError: Error, Equatable {
    /// The volume lacks room for the rest of the download plus a safety margin.
    case notEnoughSpace(needed: Int64, available: Int64)
    /// The server answered with something other than 200 or 206, or with a 206
    /// to a request for the whole file.
    case badStatus(Int)
    /// The download came out shorter or longer than the pinned size. A short one
    /// is kept, and the next attempt resumes it.
    case wrongSize(file: String, expected: Int64, actual: Int64)
    /// The downloaded file's SHA-256 isn't the pinned one. It's deleted, so the
    /// next attempt starts over.
    case wrongHash(file: String)
}

/// Sentences the Setup screen can show as they are.
extension ModelStoreError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case let .notEnoughSpace(needed, available):
            "There isn't enough free space. The download needs \(Self.bytes(needed)), and \(Self.bytes(available)) is free."
        case let .badStatus(status):
            "The download failed: the server answered with HTTP status \(status)."
        case let .wrongSize(file, expected, actual):
            // Exact counts too, since the two can round to the same size.
            "\(file) came out at \(Self.bytes(actual, exactly: true)) instead of \(Self.bytes(expected, exactly: true)). Try the download again."
        case let .wrongHash(file):
            "\(file) didn't match its pinned checksum, so it was deleted. Try the download again."
        }
    }

    private static func bytes(_ count: Int64, exactly: Bool = false) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.includesActualByteCount = exactly
        return formatter.string(fromByteCount: count)
    }
}
