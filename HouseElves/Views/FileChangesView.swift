import SwiftUI

/// The files the elves changed while working for one chat: what changed, the diff, and Undo.
struct FileChangesView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let threadID: UUID
    @State private var changes: [FileChangeSummary] = []
    @State private var isLoading = true
    @State private var error: String?

    var body: some View {
        NavigationStack {
            List {
                if let error {
                    Text(error).foregroundStyle(.red)
                }
                ForEach(changes) { change in
                    NavigationLink {
                        FileDiffView(change: change) { updated in
                            if let index = changes.firstIndex(where: { $0.id == updated.id }) {
                                changes[index] = updated
                            }
                        }
                    } label: {
                        row(change)
                    }
                }
            }
            .overlay {
                if isLoading {
                    ProgressView()
                } else if changes.isEmpty {
                    ContentUnavailableView("No file changes", systemImage: "doc",
                                           description: Text("Files the elves write or edit in this chat show up here."))
                }
            }
            .navigationTitle("File changes")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
            }
            .task { await load() }
            .refreshable { await load() }
        }
    }

    private func row(_ change: FileChangeSummary) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Image(systemName: change.symbol).foregroundStyle(change.undone ? Color.secondary : change.tint)
                Text(change.name).font(.subheadline.weight(.semibold)).lineLimit(1)
                    .strikethrough(change.undone)
                Spacer()
                if change.kept {
                    Text("+\(change.added) \u{2212}\(change.removed)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            Text(change.path).font(.caption2).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
            Text("\(store.agent(change.agentID)?.persona.name ?? "An elf") \(change.kind.rawValue) it \(change.createdAt.formatted(.relative(presentation: .named)))\(change.undone ? " · undone" : "")")
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
    }

    private func load() async {
        do {
            changes = try await store.fileChanges(in: threadID)
            error = nil
        } catch {
            self.error = LiveBackend.describe(error)
        }
        isLoading = false
    }
}

/// One change as a diff, with Undo.
struct FileDiffView: View {
    @Environment(AppStore.self) private var store
    let change: FileChangeSummary
    let onUndo: (FileChangeSummary) -> Void
    @State private var diff = ""
    @State private var current: FileChangeSummary?
    @State private var confirming = false
    @State private var error: String?

    private var shown: FileChangeSummary { current ?? change }

    var body: some View {
        ScrollView([.vertical, .horizontal]) {
            VStack(alignment: .leading, spacing: 0) {
                if let error {
                    Text(error).foregroundStyle(.red).padding()
                }
                if !shown.kept {
                    Text("This file is too big or isn't text, so there's no diff to show.")
                        .foregroundStyle(.secondary).padding()
                }
                ForEach(Array(diff.split(separator: "\n", omittingEmptySubsequences: false).enumerated()),
                        id: \.offset) { _, line in
                    Text(line.isEmpty ? " " : String(line))
                        .font(.system(.caption, design: .monospaced))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 8)
                        .background(Self.color(for: line))
                        .textSelection(.enabled)
                }
            }
        }
        .navigationTitle(shown.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Undo", systemImage: "arrow.uturn.backward") { confirming = true }
                    .disabled(shown.undone || !shown.kept)
            }
        }
        .confirmationDialog(undoQuestion, isPresented: $confirming, titleVisibility: .visible) {
            Button(shown.kind == .created ? "Delete the file" : "Put it back", role: .destructive) {
                Task { await undo() }
            }
        }
        .task {
            do {
                diff = try await store.fileChangeDiff(change.id)
            } catch {
                self.error = LiveBackend.describe(error)
            }
        }
    }

    private var undoQuestion: String {
        shown.kind == .created ? "Remove \(shown.name), which the elf created?"
            : "Put \(shown.name) back the way it was before this change?"
    }

    private func undo() async {
        do {
            let updated = try await store.undoFileChange(change.id)
            current = updated
            onUndo(updated)
            error = nil
        } catch {
            self.error = LiveBackend.describe(error)
        }
    }

    private static func color(for line: Substring) -> Color {
        if line.hasPrefix("+++") || line.hasPrefix("---") { return .clear }
        if line.hasPrefix("+") { return .green.opacity(0.15) }
        if line.hasPrefix("-") { return .red.opacity(0.15) }
        if line.hasPrefix("@@") { return .blue.opacity(0.1) }
        return .clear
    }
}
