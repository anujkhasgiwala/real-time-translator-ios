import SwiftUI
import TranslatorCore

/// Past sessions, newest first, grouped by day.
struct HistoryView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var records: [ConversationRecord]?

    var body: some View {
        Group {
            if let records {
                if records.isEmpty {
                    ContentUnavailableView(
                        "No conversations yet",
                        systemImage: "clock.arrow.circlepath",
                        description: Text(model.savesHistory
                            ? "Each session you start is saved here."
                            : "Save conversations is off in Settings.")
                    )
                } else {
                    list(records)
                }
            } else {
                ProgressView()
            }
        }
        .navigationTitle("History")
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Done") { dismiss() }
            }
        }
        .task { records = await model.history.all() }
    }

    private func list(_ records: [ConversationRecord]) -> some View {
        let days = Dictionary(grouping: records) { Calendar.current.startOfDay(for: $0.startedAt) }
        return List {
            ForEach(days.keys.sorted(by: >), id: \.self) { day in
                Section(day.formatted(date: .complete, time: .omitted)) {
                    ForEach(days[day] ?? []) { record in
                        NavigationLink {
                            ConversationDetailView(record: record)
                        } label: {
                            row(record)
                        }
                    }
                    .onDelete { offsets in
                        let doomed = offsets.compactMap { days[day]?[$0] }
                        Task {
                            for record in doomed {
                                try? await model.history.delete(record.id)
                            }
                            self.records = await model.history.all()
                        }
                    }
                }
            }
        }
    }

    private func row(_ record: ConversationRecord) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("\(record.direction.source.rawValue) → \(record.direction.target.rawValue)")
                    .font(.headline)
                if record.groupConversation {
                    Image(systemName: "person.3")
                        .foregroundStyle(.secondary)
                        .accessibilityLabel("Group")
                }
                Spacer()
                Text(record.startedAt.formatted(date: .omitted, time: .shortened))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            if let last = record.entries.last {
                Text(last.target)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Text(record.entries.count == 1 ? "1 phrase" : "\(record.entries.count) phrases")
                .font(.caption)
                .foregroundStyle(.tertiary)
        }
    }
}

/// One past session, phrase by phrase, with Copy and Share.
private struct ConversationDetailView: View {
    let record: ConversationRecord

    var body: some View {
        List {
            ForEach(Array(record.entries.enumerated()), id: \.offset) { _, entry in
                VStack(alignment: .leading, spacing: 4) {
                    Text(entry.source)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Text(entry.target)
                        .font(.body.weight(.medium))
                    Text(entry.at.formatted(date: .omitted, time: .standard))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.tertiary)
                }
                .textSelection(.enabled)
                .padding(.vertical, 2)
            }
        }
        .navigationTitle(record.startedAt.formatted(date: .abbreviated, time: .shortened))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    UIPasteboard.general.string = record.text
                } label: {
                    Label("Copy", systemImage: "doc.on.doc")
                }
                ShareLink(item: record.text) {
                    Label("Share", systemImage: "square.and.arrow.up")
                }
            }
        }
    }
}
