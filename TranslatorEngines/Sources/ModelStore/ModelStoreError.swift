import Foundation

public enum ModelStoreError: Error, Equatable {
    /// The volume lacks room for the rest of the download plus a safety margin.
    case notEnoughSpace(needed: Int64, available: Int64)
    /// The server answered with something other than 200 or 206.
    case badStatus(Int)
    /// The finished file isn't the pinned size.
    case wrongSize(file: String, expected: Int64, actual: Int64)
    /// The finished file's SHA-256 isn't the pinned one.
    case wrongHash(file: String)
}
