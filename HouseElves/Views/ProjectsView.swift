import SwiftUI
import UniformTypeIdentifiers

/// Settings > Projects: a brief and files that every chat in the project starts with.
struct ProjectsView: View {
    @Environment(AppStore.self) private var store
    @State private var naming = false
    @State private var newName = ""
    @State private var error: String?

    var body: some View {
        List {
            if let error {
                Section { Text(error).foregroundStyle(.red) }
            }
            Section {
                ForEach(store.projects) { project in
                    NavigationLink {
                        ProjectDetailView(projectID: project.id)
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(project.name).font(.headline)
                            Text(caption(for: project)).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                .onDelete { offsets in
                    for project in offsets.map({ store.projects[$0] }) {
                        Task { await attempt { try await store.deleteProject(project.id) } }
                    }
                }
            } footer: {
                Text("Every chat in a project starts with its brief and files, so you don't repeat yourself. Move a chat into one from its list of chats.")
            }
        }
        .overlay {
            if store.projects.isEmpty {
                ContentUnavailableView("No projects", systemImage: "folder",
                                       description: Text("Tap + to give a set of chats a shared brief and files."))
            }
        }
        .navigationTitle("Projects")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("New project", systemImage: "plus") { naming = true }
            }
        }
        .alert("New project", isPresented: $naming) {
            TextField("Name", text: $newName)
            Button("Create") {
                let name = newName
                newName = ""
                Task { await attempt { _ = try await store.saveProject(id: nil, name: name, brief: "") } }
            }
            Button("Cancel", role: .cancel) { newName = "" }
        }
        .task { await attempt { try await store.loadProjects() } }
    }

    private func caption(for project: Project) -> String {
        let chats = store.conversations.filter { $0.projectID == project.id }.count
        return "\(chats) chat\(chats == 1 ? "" : "s") · \(project.files.count) file\(project.files.count == 1 ? "" : "s")"
    }

    private func attempt(_ work: () async throws -> Void) async {
        do {
            try await work()
            error = nil
        } catch {
            self.error = LiveBackend.describe(error)
        }
    }
}

struct ProjectDetailView: View {
    @Environment(AppStore.self) private var store
    let projectID: UUID
    @State private var name = ""
    @State private var brief = ""
    @State private var loaded = false
    @State private var pickingFiles = false
    @State private var error: String?

    private var project: Project? { store.projects.first { $0.id == projectID } }
    private var changed: Bool { project.map { $0.name != name || $0.brief != brief } ?? false }

    var body: some View {
        Form {
            if let error {
                Section { Text(error).foregroundStyle(.red) }
            }
            Section("Name") {
                TextField("Name", text: $name)
            }
            Section {
                TextEditor(text: $brief)
                    .frame(minHeight: 140)
            } header: {
                Text("Brief")
            } footer: {
                Text("What every elf should know in these chats: the goal, the stack, how you like it done.")
            }
            Section {
                ForEach(project?.files ?? []) { file in
                    Label(file.name, systemImage: file.symbol)
                }
                .onDelete { offsets in
                    guard let files = project?.files else { return }
                    for file in offsets.map({ files[$0] }) {
                        Task { await attempt { try await store.removeProjectFile(file.id, from: projectID) } }
                    }
                }
                Button("Add files", systemImage: "paperclip") { pickingFiles = true }
            } header: {
                Text("Files")
            } footer: {
                Text("Text files are read into every chat (about 20,000 characters in all); others are named so the elves can ask.")
            }
            Section("Chats") {
                ForEach(store.conversations.filter { $0.projectID == projectID }) { chat in
                    Button {
                        store.openThreadRequest = chat.id
                    } label: {
                        Label(chat.title, systemImage: "bubble.left")
                    }
                }
                if let orchestrator = store.orchestrator {
                    Button("New chat with \(orchestrator.persona.name)", systemImage: "square.and.pencil") {
                        Task {
                            if let id = await store.newConversation(with: orchestrator.id, projectID: projectID) {
                                store.openThreadRequest = id
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle(project?.name ?? "Project")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") {
                    Task { await attempt { _ = try await store.saveProject(id: projectID, name: name, brief: brief) } }
                }
                .disabled(!changed || name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .fileImporter(isPresented: $pickingFiles, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            let urls = (try? result.get()) ?? []
            Task {
                for url in urls {
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    guard let data = try? Data(contentsOf: url) else { continue }
                    let type = UTType(filenameExtension: url.pathExtension)
                    let file = OutgoingFile(name: url.lastPathComponent,
                                            mimeType: type?.preferredMIMEType ?? "application/octet-stream", data: data)
                    await attempt { try await store.addProjectFile(file, to: projectID) }
                }
            }
        }
        .onAppear {
            guard !loaded, let project else { return }
            name = project.name
            brief = project.brief
            loaded = true
        }
    }

    private func attempt(_ work: () async throws -> Void) async {
        do {
            try await work()
            error = nil
        } catch {
            self.error = LiveBackend.describe(error)
        }
    }
}
