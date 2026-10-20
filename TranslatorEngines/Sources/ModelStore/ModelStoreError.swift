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
