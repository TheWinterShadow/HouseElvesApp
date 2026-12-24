import SwiftUI

/// Search every chat. Tap a result to open that chat.
struct SearchView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var results: [SearchResult] = []
    @State private var isSearching = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            List {
                if let error {
                    Text(error).foregroundStyle(.red)
                }
                ForEach(results) { result in
                    Button {
                        store.openThreadRequest = result.message.threadID
                        dismiss()
                    } label: {
                        row(result)
                    }
                    .buttonStyle(.plain)
                }
            }
            .overlay {
                if isSearching {
                    ProgressView()
                } else if !query.isEmpty && results.isEmpty && error == nil {
                    ContentUnavailableView.search(text: query)
                }
            }
            .navigationTitle("Search chats")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Words in any chat")
            .task(id: query) { await search() }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
            }
        }
    }

    private func row(_ result: SearchResult) -> some View {
        HStack(alignment: .top, spacing: 10) {
            if let agent = store.agent(result.agentID) {
                AvatarView(agent: agent, size: 30)
            }
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(result.chatTitle).font(.subheadline.weight(.semibold)).lineLimit(1)
                    Spacer()
                    Text(result.message.date.formatted(.relative(presentation: .named)))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Text(highlighted(result.snippet))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
                Text(result.message.sender == .user ? "You" : store.agent(result.agentID)?.persona.name ?? "")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
        .contentShape(Rectangle())
    }

    /// The words you searched for in bold.
    private func highlighted(_ snippet: String) -> AttributedString {
        var text = AttributedString(snippet)
        for word in query.split(separator: " ") where !word.isEmpty {
            var searchFrom = text.startIndex
            while let range = text[searchFrom...].range(of: word, options: .caseInsensitive) {
                text[range].inlinePresentationIntent = .stronglyEmphasized
                text[range].foregroundColor = .primary
                searchFrom = range.upperBound
            }
        }
        return text
    }

    private func search() async {
        let text = query.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else {
            results = []
            return
        }
        try? await Task.sleep(for: .milliseconds(250))  // Wait for a pause in typing.
        guard !Task.isCancelled else { return }
        isSearching = true
        defer { isSearching = false }
        do {
            results = try await store.search(text)
            error = nil
        } catch is CancellationError {
        } catch {
            self.error = LiveBackend.describe(error)
        }
    }
}
