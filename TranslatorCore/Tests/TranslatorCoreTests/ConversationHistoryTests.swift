import Foundation
import Testing
import TranslatorCore

@Suite struct ConversationHistoryTests {
    private func makeHistory() -> ConversationHistory {
        ConversationHistory(directory: FileManager.default.temporaryDirectory.appending(path: "history-\(UUID().uuidString)"))
    }

    private func record(startedAt: Date, _ pairs: [(String, String)]) -> ConversationRecord {
        var record = ConversationRecord(startedAt: startedAt, direction: enToEs)
        for (source, target) in pairs {
            record.append(.init(source: source, target: target, at: startedAt))
        }
        return record
    }

    @Test func savesUpdatesAndListsNewestFirst() async throws {
        let history = makeHistory()
        var older = record(startedAt: Date(timeIntervalSince1970: 1_000), [("hello", "hola")])
        let newer = record(startedAt: Date(timeIntervalSince1970: 2_000), [("bye", "adiós")])
        try await history.save(older)
        try await history.save(newer)
        older.append(.init(source: "thanks", target: "gracias", at: .now))
        try await history.save(older)

        let all = await history.all()
        #expect(all.map(\.id) == [newer.id, older.id])
        #expect(all.last?.entries.map(\.target) == ["hola", "gracias"])
        try await history.deleteAll()
    }

    @Test func anEmptySessionIsNotKept() async throws {
        let history = makeHistory()
        try await history.save(ConversationRecord(startedAt: .now, direction: enToEs))
        #expect(await history.all().isEmpty)
    }

    @Test func deletesOneAndAll() async throws {
        let history = makeHistory()
        let a = record(startedAt: Date(timeIntervalSince1970: 1), [("a", "a")])
        let b = record(startedAt: Date(timeIntervalSince1970: 2), [("b", "b")])
        try await history.save(a)
        try await history.save(b)
        try await history.delete(a.id)
        #expect(await history.all().map(\.id) == [b.id])
        try await history.deleteAll()
        #expect(await history.all().isEmpty)
    }

    @Test func textHasEveryExchange() {
        let text = record(startedAt: .now, [("hello", "hola"), ("bye", "adiós")]).text
        #expect(text.hasPrefix("English → Spanish, "))
        #expect(text.contains("hello\n→ hola"))
        #expect(text.contains("bye\n→ adiós"))
    }
}
