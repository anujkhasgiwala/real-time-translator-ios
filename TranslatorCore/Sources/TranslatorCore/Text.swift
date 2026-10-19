import Foundation

extension String {
    /// The string without leading or trailing whitespace and newlines, as defined by
    /// Foundation's `.whitespacesAndNewlines`. That's the same set as Python's
    /// `str.strip()`, except that Python also strips U+001C–U+001F and Foundation also
    /// strips U+200B ZERO WIDTH SPACE. Neither shows up in model output.
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
