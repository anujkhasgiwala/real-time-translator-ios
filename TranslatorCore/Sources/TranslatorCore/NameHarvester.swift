import Foundation

/// Finds the names in one translated phrase, so later phrases spell them the same way and
/// keep them untranslated, without anyone listing them first.
///
/// A name is a run of capitalized words, such as "Mateo" or "Taquería El Farolito", that the
/// model kept as it is in both lines: "Mateo vino" → "Mateo came". A word a translation
/// changes ("Hola" → "Hello") isn't one. Only scripts with capitals take part, so a phrase
/// in or into Hindi or Japanese finds nothing.
public enum NameHarvester {
    /// Capitalized words that turn up in both lines without being names.
    static let ignored: Set<String> = [
        "I", "A", "O", "Y", "E", "No", "Ok", "OK", "Okay", "Sí", "Si", "Mm", "Ah", "Oh", "Eh",
        "El", "La", "Los", "Las", "Le", "Il", "Lo", "Un", "Una", "De", "Del", "Da", "Di",
        "Mamá", "Papá", "Mama", "Papa", "Taxi", "Hotel", "Bar", "Pizza", "Wifi", "WiFi",
    ]

    public static func names(source: String, target: String) -> [String] {
        let targetRuns = Set(capitalizedRuns(target))
        let targetWords = Set(targetRuns.flatMap { $0.split(separator: " ").map(String.init) })
        var found: [String] = []
        for run in capitalizedRuns(source) {
            // The whole run, or failing that its longest part kept as it is: "Casa Blanca" can
            // come back as "the Casa Blanca restaurant", "Doña Rosa" as "Mrs. Rosa".
            let candidate: String? = if targetRuns.contains(run) {
                run
            } else {
                run.split(separator: " ").map(String.init).filter { targetWords.contains($0) }.max { $0.count < $1.count }
            }
            guard let name = candidate.map(trimmingArticles), isNameLike(name), !found.contains(name) else { continue }
            found.append(name)
        }
        return found
    }

    /// Runs of words that start with a capital letter, joined by single spaces.
    static func capitalizedRuns(_ text: String) -> [String] {
        var runs: [String] = []
        var run: [String] = []
        for token in text.split(whereSeparator: { $0.isWhitespace }) {
            let word = token.trimmingCharacters(in: .punctuationCharacters.union(.symbols))
            let endsClause = token.last.map { ".,;:!?¡¿\"”)".contains($0) } ?? false
            if let first = word.first, first.isUppercase, word.allSatisfy({ $0.isLetter || $0 == "'" || $0 == "-" }) {
                run.append(word)
            } else if !run.isEmpty {
                runs.append(run.joined(separator: " "))
                run = []
            }
            if endsClause, !run.isEmpty {
                runs.append(run.joined(separator: " "))
                run = []
            }
        }
        if !run.isEmpty { runs.append(run.joined(separator: " ")) }
        return runs
    }

    private static func trimmingArticles(_ run: String) -> String {
        var words = run.split(separator: " ").map(String.init)
        while let first = words.first, words.count > 1, ignored.contains(first) {
            words.removeFirst()
        }
        return words.joined(separator: " ")
    }

    private static func isNameLike(_ name: String) -> Bool {
        let words = name.split(separator: " ")
        guard !words.isEmpty, words.count <= 4, name.count >= 2 else { return false }
        if words.count == 1, ignored.contains(name) { return false }
        // A word in capitals is shouting or an acronym, not a name to spell.
        return !words.allSatisfy { $0.count > 1 && $0.allSatisfy { !$0.isLowercase } }
    }
}

/// The names one session has heard, newest last, at most `limit`.
public struct HeardNames: Sendable, Equatable {
    public let limit: Int
    public private(set) var names: [String] = []

    public init(limit: Int = 15) {
        self.limit = limit
    }

    /// Adds the names, and returns whether the list changed.
    @discardableResult
    public mutating func add(_ new: [String]) -> Bool {
        let before = names
        for name in new {
            names.removeAll { $0 == name }
            names.append(name)
        }
        if names.count > limit {
            names.removeFirst(names.count - limit)
        }
        return names != before
    }
}
