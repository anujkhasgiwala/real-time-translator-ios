import Foundation

/// Translating the text in a photo: a sign, a menu, a label. Gemma reads the text and
/// translates it in one answer, in two blocks: the original as written, then the translation.
public enum ImageTranslation {
    /// What Gemma answers when there's no text to read.
    static let noTextMarker = "NO TEXT"

    /// The prompts for one image. The text is probably in `direction.source`, but Gemma reads
    /// whatever language it's in.
    public static func prompts(direction: Direction) -> (system: String, user: String) {
        let target = direction.target.rawValue
        let system = "You are an expert translator reading text in photos: signs, menus, labels, "
            + "documents and screens. Read every piece of text in the image, in reading order, and "
            + "translate it into natural, everyday \(direction.target.dialectHint). Keep numbers, prices, "
            + "times and names exactly as written. Do not describe the image, and do not add notes "
            + "or explanations.\n\n"
            + "Strict Output Format:\n"
            + "Original:\n<the text exactly as written, one line per line of text>\n"
            + "\(target):\n<the translation, line for line>\n\n"
            + "If the image has no readable text, answer only: \(noTextMarker)"
        let user = "Translate the text in this image into \(target). "
            + "It is probably \(direction.source.rawValue), but read it in whatever language it is."
        return (system, user)
    }

    public enum Result: Equatable, Sendable {
        case translated(original: String, translation: String)
        /// The image had no text Gemma could read.
        case noText
        /// Gemma answered outside the format: shown as it is.
        case unformatted(String)
    }

    /// Splits the answer at its "<Target>:" heading. A missing "Original:" heading leaves the
    /// lines before it as the original.
    public static func parse(_ raw: String, direction: Direction) -> Result {
        let text = raw.trimmed
        if text.isEmpty || text.uppercased().hasPrefix(noTextMarker) { return .noText }
        let lines = text.components(separatedBy: .newlines)
        let target = direction.target.rawValue.lowercased()
        guard let split = lines.firstIndex(where: { heading($0) == target }) else {
            return .unformatted(text)
        }
        var original = Array(lines[..<split])
        if let first = original.firstIndex(where: { !$0.trimmed.isEmpty }), heading(original[first]) == "original" {
            original.remove(at: first)
        }
        let translation = lines[(split + 1)...].joined(separator: "\n").trimmed
        guard !translation.isEmpty else { return .unformatted(text) }
        return .translated(original: original.joined(separator: "\n").trimmed, translation: translation)
    }

    /// "spanish" for a line that is only "Spanish:" (or "**Spanish:**"), else nil.
    private static func heading(_ line: String) -> String? {
        let bare = line.trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "*#_ "))
        guard bare.hasSuffix(":") || bare.hasSuffix("：") else { return nil }
        return String(bare.dropLast()).trimmed.lowercased()
    }
}
