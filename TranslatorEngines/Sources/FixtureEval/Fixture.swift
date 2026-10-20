import Foundation
import TranslatorCore

/// One entry of Fixtures/fixtures.json: a phrase recorded with a macOS voice.
public struct Fixture: Decodable, Sendable, Equatable {
    public let id: String
    public let language: String
    public let voice: String
    public let target: String
    public let text: String
    /// Accepted renderings of the phrase's number in the translation, if it has one.
    public let numbers: [String]?

    /// Every fixture listed in `directory`/fixtures.json, in file order.
    public static func all(in directory: URL) throws -> [Fixture] {
        let manifest = directory.appendingPathComponent("fixtures.json")
        return try JSONDecoder().decode([Fixture].self, from: Data(contentsOf: manifest))
    }

    /// The recording, from `directory`/wav/<id>.wav. Throws
    /// `FixtureEvalError.unreadableRecording` when it's missing or isn't 16-bit mono PCM.
    public func audio(in directory: URL) throws -> (samples: [Int16], sampleRate: Int) {
        do {
            return try WAVDecoder.decode(Data(contentsOf: directory.appendingPathComponent("wav/\(id).wav")))
        } catch {
            // WAVDecodeError has no message of its own; Foundation's file errors do.
            let reason = (error as? WAVDecodeError).map { "\($0)" } ?? error.localizedDescription
            throw FixtureEvalError.unreadableRecording(fixture: id, reason: reason)
        }
    }

    /// The direction to translate in. Throws when a language isn't one the app has, or
    /// when both are the same, which `TranslationPipeline` would trap on.
    public func direction() throws -> Direction {
        guard let source = Language(rawValue: language) else {
            throw FixtureEvalError.unknownLanguage(fixture: id, language: language)
        }
        guard let target = Language(rawValue: self.target) else {
            throw FixtureEvalError.unknownLanguage(fixture: id, language: self.target)
        }
        guard source != target else {
            throw FixtureEvalError.sameLanguage(fixture: id, language: language)
        }
        return Direction(source: source, target: target)
    }

    /// Throws whatever would stop `evaluate` before it runs this fixture: an unknown or
    /// repeated language, or a recording that's missing or doesn't decode. engine-eval
    /// checks every fixture this way before it spends seconds loading the model.
    public func validate(in directory: URL) throws {
        _ = try direction()
        _ = try audio(in: directory)
    }
}
