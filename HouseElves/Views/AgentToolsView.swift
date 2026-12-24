import SwiftUI

/// Choose an elf's tools. Each switch is a whole toolset (everything from one connection,
/// like GitHub or the server controls). Giving an elf one of Dobby's shared toolsets moves it:
/// Dobby then hands that kind of work to this elf instead of doing it himself.
struct AgentToolsView: View {
    @Environment(AppStore.self) private var store
    let agent: Agent
    @State private var choices: [ToolsetChoice] = []
    @State private var isLoading = true
    @State private var isSaving = false
    @State private var error: String?

    var body: some View {
        List {
            if let error {
                Section { Text(error).foregroundStyle(.red) }
            }
            Section {
                ForEach($choices) { $choice in
                    Toggle(isOn: Binding(
                        get: { choice.granted || choice.fromConfig },
                        set: { on in
                            choice.granted = on
                            Task { await save() }
                        }
                    )) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(choice.title)
                            Text(caption(for: choice))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .disabled(choice.fromConfig || isSaving)
                }
            } footer: {
                Text("Giving \(agent.persona.name) one of Dobby's shared toolsets moves it to \(agent.persona.name), and Dobby hands that kind of work over. Locked ones come from the server's mcp.json.")
            }
        }
        .overlay { if isLoading { ProgressView() } }
        .navigationTitle("\(agent.persona.name)'s tools")
        .task { await load() }
    }

    private func caption(for choice: ToolsetChoice) -> String {
        var parts = ["\(choice.toolCount) tool\(choice.toolCount == 1 ? "" : "s")"]
        if choice.fromConfig {
            parts.append("set in mcp.json")
        } else if !choice.granted, let holder = choice.heldBy {
            parts.append("now with \(holder)")
        }
        if !choice.detail.isEmpty { parts.append(choice.detail) }
        return parts.joined(separator: " · ")
    }

    private func load() async {
        do {
            choices = try await store.toolsets(of: agent.id)
        } catch {
            self.error = "Couldn't load the tools. \(LiveBackend.describe(error))"
        }
        isLoading = false
    }

    private func save() async {
        isSaving = true
        defer { isSaving = false }
        do {
            let names = choices.filter { $0.granted && !$0.fromConfig }.map(\.name)
            choices = try await store.setToolsets(names, of: agent.id)
            error = nil
        } catch {
            self.error = "Couldn't change the tools. \(LiveBackend.describe(error))"
            await load()
        }
    }
}
