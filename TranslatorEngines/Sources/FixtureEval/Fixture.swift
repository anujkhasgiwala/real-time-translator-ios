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

    /// The recording, from `directory`/wav/<id>.wav.
    public func audio(in directory: URL) throws -> (samples: [Int16], sampleRate: Int) {
        try WAVDecoder.decode(Data(contentsOf: directory.appendingPathComponent("wav/\(id).wav")))
    }
}
