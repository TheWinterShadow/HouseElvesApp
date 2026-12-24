import SwiftUI

/// The server's action log, newest first: every message, model call, tool call, approval and
/// hand-off. Pull to refresh. Tap an entry for every detail, to see exactly what happened.
struct ActivityLogView: View {
    @Environment(AppStore.self) private var store
    @State private var entries: [ActivityEntry] = []
    @State private var error: String?
    @State private var onlyProblems = false

    var body: some View {
        List {
            Toggle("Only problems", isOn: $onlyProblems)
            ForEach(shown) { entry in
                NavigationLink {
                    ActivityDetailView(entry: entry)
                } label: {
                    ActivityRow(entry: entry)
                }
            }
        }
        .overlay {
            if let error {
                ContentUnavailableView("Couldn't load the log", systemImage: "exclamationmark.triangle",
                                       description: Text(error))
            } else if entries.isEmpty {
                ProgressView()
            }
        }
        .themedBackground()
        .navigationTitle("Activity log")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await load() }
        .task { await load() }
    }

    private var shown: [ActivityEntry] {
        onlyProblems ? entries.filter(\.isProblem) : entries
    }

    private func load() async {
        do {
            entries = try await store.activityLog(limit: 300)
            error = nil
        } catch {
            self.error = LiveBackend.describe(error)
        }
    }
}

struct ActivityRow: View {
    let entry: ActivityEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(entry.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(entry.isProblem ? Color.red : Color.primary)
                Spacer()
                Text(entry.date, format: .dateTime.hour().minute().second())
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            if !entry.summary.isEmpty {
                Text(entry.summary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
        }
    }
}

struct ActivityDetailView: View {
    let entry: ActivityEntry

    var body: some View {
        List {
            Section {
                LabeledContent("What", value: entry.title)
                LabeledContent("When", value: entry.date.formatted(date: .abbreviated, time: .standard))
            }
            ForEach(entry.fields, id: \.key) { field in
                Section(field.key) {
                    Text(field.value)
                        .font(.footnote.monospaced())
                        .textSelection(.enabled)
                }
            }
        }
        .navigationTitle(entry.title)
        .navigationBarTitleDisplayMode(.inline)
    }
}
