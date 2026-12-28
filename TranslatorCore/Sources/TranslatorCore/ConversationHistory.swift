import Foundation

/// One past session, as History shows it: when it ran, which way, and what was said.
public struct ConversationRecord: Codable, Equatable, Sendable, Identifiable {
    public struct Entry: Codable, Equatable, Sendable {
        public let source: String
        public let target: String
        public let at: Date

        public init(source: String, target: String, at: Date) {
            self.source = source
            self.target = target
            self.at = at
        }
    }

    public let id: UUID
    public let startedAt: Date
    public let direction: Direction
    public var groupConversation: Bool
    public private(set) var entries: [Entry]

    public init(id: UUID = UUID(), startedAt: Date, direction: Direction, groupConversation: Bool = false, entries: [Entry] = []) {
        self.id = id
        self.startedAt = startedAt
        self.direction = direction
        self.groupConversation = groupConversation
        self.entries = entries
    }

    public mutating func append(_ entry: Entry) {
        entries.append(entry)
    }

    /// The whole conversation as text, for Copy and Share.
    public var text: String {
        let header = "\(direction.source.rawValue) → \(direction.target.rawValue), "
            + startedAt.formatted(date: .abbreviated, time: .shortened)
        let lines = entries.map { "\($0.source)\n→ \($0.target)" }
        return ([header] + lines).joined(separator: "\n\n")
    }
}

/// The past sessions, one JSON file each, in a folder on this iPhone. Nothing leaves it.
/// A session is saved after every phrase, so one that ends badly keeps what it had.
public actor ConversationHistory {
    public let directory: URL

    public init(directory: URL) {
        self.directory = directory
    }

    /// Writes the record, replacing its earlier version. A record with no entries isn't kept.
    public func save(_ record: ConversationRecord) throws {
        guard !record.entries.isEmpty else { return }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(record).write(to: file(for: record.id), options: [.atomic, .completeFileProtection])
    }

    /// Every record, newest first. Files that don't read are skipped.
    public func all() -> [ConversationRecord] {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return files
            .filter { $0.pathExtension == "json" }
            .compactMap { try? decoder.decode(ConversationRecord.self, from: Data(contentsOf: $0)) }
            .sorted { $0.startedAt > $1.startedAt }
    }

    public func delete(_ id: UUID) throws {
        let url = file(for: id)
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
    }

    public func deleteAll() throws {
        if FileManager.default.fileExists(atPath: directory.path) {
            try FileManager.default.removeItem(at: directory)
        }
    }

    private func file(for id: UUID) -> URL {
        directory.appending(path: "\(id.uuidString).json")
    }
}
