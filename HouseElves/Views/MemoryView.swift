import SwiftUI

/// Long-term memory. With no elf: the team's shared memory, every lesson, standing instruction
/// and lasting fact that every elf reads before every task. With an elf: only what that elf
/// saved for itself about its specialty. Swipe one away to make them forget it.
struct MemoryView: View {
    @Environment(AppStore.self) private var store
    /// Whose own memory to show; nil for the team's shared memory.
    var agent: Agent? = nil
    @State private var entries: [MemoryEntry] = []
    @State private var loaded = false
    @State private var error: String?
    @State private var forgetting: MemoryEntry?

    var body: some View {
        List {
            Section {
                ForEach(entries) { entry in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(entry.text)
                            .textSelection(.enabled)
                        Text(entry.savedAt, format: .dateTime.month().day().year().hour().minute())
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 2)
                    .swipeActions {
                        Button("Forget", systemImage: "trash", role: .destructive) { forgetting = entry }
                    }
                }
            } footer: {
                if !entries.isEmpty {
                    if let agent {
                        Text("Only \(agent.persona.name) reads these. The team's shared memory is in Settings > Long-term memory.")
                    } else {
                        Text("Chats themselves aren't kept here: only what an elf chose to save for the long run. To add something, tell any elf \"remember that…\" or \"from now on…\".")
                    }
                }
            }
        }
        .overlay {
            if let error {
                ContentUnavailableView("Couldn't load memory", systemImage: "exclamationmark.triangle",
                                       description: Text(error))
            } else if !loaded {
                ProgressView()
            } else if entries.isEmpty {
                ContentUnavailableView("Nothing saved yet", systemImage: "brain.head.profile",
                                       description: Text(emptyHint))
            }
        }
        .animation(.snappy, value: entries)
        .themedBackground()
        .navigationTitle(agent.map { "\($0.persona.name)'s memory" } ?? "Long-term memory")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await load() }
        .task { await load() }
        .alert("Forget this?", isPresented: Binding(get: { forgetting != nil }, set: { if !$0 { forgetting = nil } }),
               presenting: forgetting) { entry in
            Button("Forget", role: .destructive) { Task { await forget(entry) } }
            Button("Cancel", role: .cancel) {}
        } message: { entry in
            Text("\"\(entry.text)\"\n\nNo elf will see it again.")
        }
    }

    private func load() async {
        do {
            entries = try await store.memoryEntries(of: agent?.id)
            error = nil
        } catch {
            self.error = LiveBackend.describe(error)
        }
        loaded = true
    }

    private var emptyHint: String {
        guard let agent else {
            return "Tell an elf \"remember that…\" or \"from now on…\", or give it a lesson, and it shows up here."
        }
        return "When \(agent.persona.name) learns how you like \(agent.role.title.lowercased()) work done, it saves it here. "
            + "You can also tell \(agent.persona.name) \"remember that…\"."
    }

    private func forget(_ entry: MemoryEntry) async {
        do {
            try await store.forgetMemory(entry.id)
            entries.removeAll { $0.id == entry.id }
        } catch {
            store.problem = "Couldn't forget that. \(LiveBackend.describe(error))"
        }
    }
}
