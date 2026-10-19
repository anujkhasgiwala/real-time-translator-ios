import Foundation

extension String {
    /// The string without leading or trailing whitespace and newlines (Python's strip()).
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
