import PhotosUI
import SwiftUI
import UIKit

/// Agents and settings: rename agents and swap avatars. Roles and tools stay fixed.
struct AgentsView: View {
    @Environment(AppStore.self) private var store
    @AppStorage(AppearanceSetting.storageKey) private var appearance: AppearanceSetting = .system
    @AppStorage(ThemeKind.storageKey) private var themeKind: ThemeKind = .classic
    @State private var confirmingFullReset = false
    @State private var isResetting = false

    private var orchestratorName: String { store.orchestrator?.persona.name ?? "the orchestrator" }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(store.agents) { agent in
                        NavigationLink(value: agent.id) {
                            HStack(spacing: 12) {
                                AvatarView(agent: agent, size: 40)
                                    .padding(4)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(agent.persona.name).font(.headline)
                                    Text(agent.role.title)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                } footer: {
                    Text("\(store.orchestrator?.persona.name ?? "The orchestrator") creates new agents when a request needs a skill nobody has, after you approve. Names, photos and tone are yours to change; each agent's role and tool access stay fixed.")
                }

                ServerSection()

                Section {
                    NavigationLink {
                        MemoryView()
                    } label: {
                        Label("Long-term memory", systemImage: "brain.head.profile")
                    }
                    if !store.isDemoMode {
                        NavigationLink {
                            UsageView()
                        } label: {
                            Label("Usage", systemImage: "gauge.with.dots.needle.50percent")
                        }
                        NavigationLink {
                            ProjectsView()
                        } label: {
                            Label("Projects", systemImage: "folder")
                        }
                        NavigationLink {
                            ScheduledTasksView()
                        } label: {
                            Label("Scheduled tasks", systemImage: "clock.badge.checkmark")
                        }
                        NavigationLink {
                            ActivityLogView()
                        } label: {
                            Label("Activity log", systemImage: "list.bullet.rectangle")
                        }
                    }
                } footer: {
                    Text("Memory holds the lessons and standing instructions every elf follows. Each elf's own memory is on its page above. The activity log shows everything they did.")
                }

                if !store.isDemoMode {
                    MorningSection()
                    PhoneDataSection()
                }

                Section {
                    Link(destination: URL(string: "https://zenquotes.io/")!) {
                        Label("Inspirational quotes provided by ZenQuotes API", systemImage: "quote.opening")
                    }
                } header: {
                    Text("Home screen widget")
                } footer: {
                    Text("The widget's quote of the day comes from ZenQuotes (or FavQs if ZenQuotes is down). Long-press the widget and choose Edit Widget to pick its theme.")
                }

                Section {
                    ThemePicker(selection: $themeKind)
                        .listRowInsets(EdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 0))
                    if themeKind == .classic {
                        Picker("Appearance", selection: $appearance) {
                            ForEach(AppearanceSetting.allCases) { option in
                                Text(option.title).tag(option)
                            }
                        }
                        .pickerStyle(.segmented)
                    }
                } header: {
                    Text("Theme")
                } footer: {
                    Text(themeKind == .classic ? "Classic follows light and dark mode." : themeKind.theme.summary)
                }

                Section {
                    Button("Reset everything", systemImage: "trash", role: .destructive) {
                        confirmingFullReset = true
                    }
                    .disabled(isResetting)
                } footer: {
                    Text("Deletes every agent except \(orchestratorName), and every chat, task, approval and memory. "
                         + "You start over with a fresh \(orchestratorName).")
                }
            }
            .oneWayDoor(
                isPresented: $confirmingFullReset,
                title: "Reset everything?",
                explanation: "All agents except \(orchestratorName) are deleted, along with every chat, task, "
                    + "approval and memory\(store.isDemoMode ? "" : " on your server").",
                finalTitle: "Really start over?",
                finalMessage: "There's no undo. Everything is gone for good, on every device.",
                actionLabel: "Reset everything"
            ) {
                Task {
                    isResetting = true
                    do {
                        try await store.resetEverything()
                    } catch {
                        store.problem = "Couldn't reset. \(LiveBackend.describe(error))"
                    }
                    isResetting = false
                }
            }
            .themedBackground()
            .navigationTitle("Settings")
            .sectionSwitcher()
            .navigationDestination(for: UUID.self) { id in
                AgentEditView(agentID: id)
            }
        }
    }
}

struct AgentEditView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let agentID: UUID

    @State private var persona = Persona(name: "", avatarSymbol: "questionmark", tone: "")
    @State private var loaded = false
    @State private var photoItem: PhotosPickerItem?
    @State private var photoError = false
    @State private var confirmingClear = false
    @State private var confirmingDelete = false
    @State private var isWorking = false

    private let symbols = [
        "wand.and.stars", "calendar", "hammer.fill", "building.columns.fill",
        "book.fill", "envelope.fill", "airplane", "house.fill", "sparkles", "leaf.fill", "flame.fill",
        "moon.stars.fill", "pawprint.fill", "cup.and.saucer.fill", "key.fill",
    ]

    var body: some View {
        if let agent = store.agent(agentID) {
            Form {
                Section {
                    HStack {
                        Spacer()
                        AvatarView(agent: preview(of: agent), size: 88)
                            .padding(8)
                        Spacer()
                    }
                    .listRowBackground(Color.clear)
                }

                Section("Name") {
                    TextField("Name", text: $persona.name)
                }

                Section {
                    PhotosPicker(selection: $photoItem, matching: .images) {
                        Label(persona.avatarImageData == nil ? "Choose photo" : "Change photo",
                              systemImage: "photo.on.rectangle")
                    }
                    .accessibilityIdentifier("choosePhoto")
                    if persona.avatarImageData != nil {
                        Button("Remove photo", systemImage: "trash", role: .destructive) {
                            persona.avatarImageData = nil
                        }
                    }
                } header: {
                    Text("Photo")
                } footer: {
                    Text(photoError ? "That image couldn't be loaded. Try another one." : "A photo replaces the icon in the circle.")
                }

                Section("Icon") {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 6), spacing: 12) {
                        ForEach(symbols, id: \.self) { symbol in
                            let selected = persona.avatarImageData == nil && persona.avatarSymbol == symbol
                            Button {
                                persona.avatarSymbol = symbol
                                persona.avatarImageData = nil
                            } label: {
                                Image(systemName: symbol)
                                    .font(.title3)
                                    .frame(width: 44, height: 44)
                                    .background(selected ? agent.role.tint.opacity(0.2) : Color.clear, in: .circle)
                                    .foregroundStyle(selected ? agent.role.tint : Color.secondary)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(symbol)
                        }
                    }
                    .padding(.vertical, 4)
                }

                Section("Tone") {
                    TextField("How it talks", text: $persona.tone, axis: .vertical)
                }

                Section("Role") {
                    LabeledContent("Role", value: agent.role.title)
                    if agent.role.isOrchestrator || store.isDemoMode {
                        LabeledContent("Tools", value: agent.role.toolSummary)
                    } else {
                        NavigationLink {
                            AgentToolsView(agent: agent)
                        } label: {
                            LabeledContent("Tools", value: agent.role.toolSummary)
                        }
                    }
                }

                Section {
                    NavigationLink {
                        if agent.role.isOrchestrator {
                            MemoryView()
                        } else {
                            MemoryView(agent: agent)
                        }
                    } label: {
                        Label(agent.role.isOrchestrator ? "Long-term memory" : "\(agent.persona.name)'s memory",
                              systemImage: "brain.head.profile")
                    }
                } header: {
                    Text("Memory")
                } footer: {
                    Text(agent.role.isOrchestrator
                         ? "\(agent.persona.name)'s memory is the team's shared memory."
                         : "What \(agent.persona.name) learned about how you like its work done. Only "
                           + "\(agent.persona.name) reads it.")
                }

                Section {
                    Button("Clear chat and history", systemImage: "arrow.counterclockwise", role: .destructive) {
                        confirmingClear = true
                    }
                    if !agent.role.isOrchestrator {
                        Button("Delete \(agent.persona.name)", systemImage: "trash", role: .destructive) {
                            confirmingDelete = true
                        }
                    }
                } header: {
                    Text("Start over")
                } footer: {
                    Text(agent.role.isOrchestrator
                         ? "\(agent.persona.name) runs the house, so he can be cleared but not deleted."
                         : "Deleting removes \(agent.persona.name) completely. Any tools they took over go back to "
                           + "\(store.orchestrator?.persona.name ?? "the orchestrator").")
                }
                .disabled(isWorking)
            }
            .oneWayDoor(
                isPresented: $confirmingClear,
                title: "Clear \(agent.persona.name)'s chat and history?",
                explanation: "Their chat, tasks and private notes are deleted. \(agent.persona.name) stays, with the "
                    + "same name and photo.",
                finalMessage: "There's no undo. The chat and history are gone for good.",
                actionLabel: "Clear everything"
            ) {
                perform { try await store.resetAgent(agentID) }
            }
            .oneWayDoor(
                isPresented: $confirmingDelete,
                title: "Delete \(agent.persona.name)?",
                explanation: "\(agent.persona.name), their chat, tasks and notes are all removed. "
                    + "\(store.orchestrator?.persona.name ?? "The orchestrator") can create a new agent later if you need one.",
                finalTitle: "Delete \(agent.persona.name) for good?",
                finalMessage: "There's no undo.",
                actionLabel: "Delete"
            ) {
                perform(thenLeave: true) { try await store.deleteAgent(agentID) }
            }
            .themedBackground()
            .navigationTitle(persona.name.isEmpty ? agent.persona.name : persona.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        store.updatePersona(persona, for: agentID)
                        dismiss()
                    }
                    .disabled(persona.name.trimmingCharacters(in: .whitespaces).isEmpty || persona == agent.persona)
                }
            }
            .onAppear {
                guard !loaded else { return }
                persona = agent.persona
                loaded = true
            }
            .onChange(of: photoItem) {
                guard let item = photoItem else { return }
                Task {
                    if let data = try? await item.loadTransferable(type: Data.self),
                       let avatar = Self.avatarData(from: data) {
                        persona.avatarImageData = avatar
                        photoError = false
                    } else {
                        photoError = true
                    }
                    photoItem = nil
                }
            }
        }
    }

    /// Shrinks a picked photo to a small square-friendly JPEG so it is cheap to store and send to the server.
    static func avatarData(from data: Data, maxSide: CGFloat = 512) -> Data? {
        guard let image = UIImage(data: data), image.size.width > 0, image.size.height > 0 else { return nil }
        let scale = min(1, maxSide / max(image.size.width, image.size.height))
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let resized = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
        return resized.jpegData(compressionQuality: 0.85)
    }

    /// Runs a reset or delete, shows any error, and leaves the page when the agent is gone.
    private func perform(thenLeave: Bool = false, _ work: @escaping () async throws -> Void) {
        Task {
            isWorking = true
            do {
                try await work()
                if thenLeave { dismiss() }
            } catch {
                store.problem = LiveBackend.describe(error)
            }
            isWorking = false
        }
    }

    private func preview(of agent: Agent) -> Agent {
        var copy = agent
        copy.persona = persona
        copy.status = .idle
        return copy
    }
}

/// What the elves may read from this iPhone. Each switch asks iOS for permission the first time.
struct PhoneDataSection: View {
    @AppStorage(PhoneData.Source.calendar.storageKey) private var calendar = false
    @AppStorage(PhoneData.Source.contacts.storageKey) private var contacts = false
    @AppStorage(PhoneData.Source.health.storageKey) private var health = false

    var body: some View {
        Section {
            share(.calendar, $calendar)
            share(.contacts, $contacts)
            share(.health, $health)
        } header: {
            Text("iPhone data")
        } footer: {
            Text("Lets the elves look things up on this iPhone when they need to: your Apple calendars and reminders, contacts, and Health (steps, sleep, workouts). It goes only to your own server. With Health on, Dobby nudges you to move on slow afternoons, at most three times a day. If a switch won't stay on, allow it in the iPhone's Settings > Privacy & Security.")
        }
    }

    private func share(_ source: PhoneData.Source, _ isOn: Binding<Bool>) -> some View {
        Toggle(isOn: Binding(
            get: { isOn.wrappedValue },
            set: { wanted in
                if wanted {
                    Task { isOn.wrappedValue = await PhoneData.shared.enable(source) }
                } else {
                    PhoneData.shared.disable(source)
                    isOn.wrappedValue = false
                }
            }
        )) {
            Label(source.title, systemImage: source.symbol)
        }
    }
}

/// The good-morning chat: it goes out by itself, and this sends one now to try it.
struct MorningSection: View {
    @Environment(AppStore.self) private var store
    @State private var isSending = false
    @State private var isTesting = false
    @State private var pushResult: String?

    var body: some View {
        Section {
            Button {
                Task {
                    isSending = true
                    do {
                        try await store.sendMorningCheckIn()
                    } catch {
                        store.problem = "Couldn't start the morning check-in. \(LiveBackend.describe(error))"
                    }
                    isSending = false
                }
            } label: {
                if isSending {
                    HStack { ProgressView(); Text("Starting…") }
                } else {
                    Label("Send it now", systemImage: "sun.max")
                }
            }
            .disabled(isSending)

            Button {
                Task {
                    isTesting = true
                    do {
                        pushResult = try await store.testPush().joined(separator: "\n")
                    } catch {
                        pushResult = LiveBackend.describe(error)
                    }
                    isTesting = false
                }
            } label: {
                if isTesting {
                    HStack { ProgressView(); Text("Sending…") }
                } else {
                    Label("Send a test notification", systemImage: "bell.badge")
                }
            }
            .disabled(isTesting)
            if let pushResult {
                Text(pushResult)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("Morning check-in & notifications")
        } footer: {
            Text("Every morning between 8 and 9, \(store.orchestrator?.persona.name ?? "the orchestrator") starts a new chat with what's on your calendar, a question about what's on your mind, and local news.")
        }
    }
}

/// Connect to your server. Everything lives there, so connecting a new phone, or this one
/// after a reinstall, loads all your agents, chats and tasks.
struct ServerSection: View {
    @Environment(AppStore.self) private var store

    @State private var address = BackendConfiguration.serverURL?.absoluteString ?? ""
    @State private var token = ""
    @State private var isConnecting = false
    @State private var error: String?
    @State private var confirmingRestart = false
    @State private var isRestarting = false
    @State private var confirmingShutdown = false

    var body: some View {
        Section {
            HStack(spacing: 8) {
                Text("Status")
                Spacer()
                Image(systemName: statusSymbol)
                    .imageScale(.small)
                    .foregroundStyle(statusColor)
                Text(statusText)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("serverStatus")

            TextField("Server address", text: $address, prompt: Text("https://mac.tailnet.ts.net"))
                .keyboardType(.URL)
                .textContentType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .accessibilityIdentifier("serverAddressField")
            SecureField(store.isDemoMode ? "Token" : "Token (saved)", text: $token)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()

            Button {
                Task { await connect() }
            } label: {
                if isConnecting {
                    HStack { ProgressView(); Text("Connecting…") }
                } else {
                    Text(store.isDemoMode ? "Connect" : "Reconnect")
                }
            }
            .disabled(isConnecting || BackendConfiguration.normalizedURL(address) == nil || tokenToUse.isEmpty)

            if case let .offline(reason) = store.connection, error == nil, !reason.isEmpty {
                Text(reason)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
            }

            if let error {
                Text(error)
                    .font(.footnote)
                    .foregroundStyle(.red)
            }

            if !store.isDemoMode {
                Button {
                    confirmingRestart = true
                } label: {
                    if isRestarting {
                        HStack { ProgressView(); Text("Restarting…") }
                    } else {
                        Label("Restart server", systemImage: "arrow.clockwise")
                    }
                }
                .disabled(isRestarting)
                .alert("Restart the server?", isPresented: $confirmingRestart) {
                    Button("Restart", role: .destructive) { Task { await restart() } }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("Anything the elves are in the middle of stops. It checks that its code still loads first, and the app reconnects by itself.")
                }

                Button(role: .destructive) {
                    confirmingShutdown = true
                } label: {
                    Label("Shut down server", systemImage: "power")
                }
                .disabled(isRestarting)
                .oneWayDoor(
                    isPresented: $confirmingShutdown,
                    title: "Shut down the server?",
                    explanation: "Everything the elves are doing stops, and the app can't reach them until the server is started again at the Mac.",
                    finalTitle: "Really shut it down?",
                    finalMessage: "You'll need to be at the Mac to start it again (uv run house-elves).",
                    actionLabel: "Shut down"
                ) {
                    Task { await shutDown() }
                }

                Button("Use demo mode instead", role: .destructive) {
                    store.useDemoMode()
                    token = ""
                }
            }
        } header: {
            Text("Server")
        } footer: {
            Text("Enter your House Elves server and its token. Everything is loaded from the server, so a new phone or a reinstall picks up where you left off. Leave it empty to use demo mode.")
        }
    }

    private func shutDown() async {
        error = nil
        do {
            try await store.shutdownServer()
        } catch {
            self.error = LiveBackend.describe(error)
        }
    }

    private func restart() async {
        isRestarting = true
        error = nil
        do {
            try await store.restartServer()
            try? await Task.sleep(for: .seconds(8))  // Long enough to see it drop and come back.
        } catch {
            self.error = LiveBackend.describe(error)
        }
        isRestarting = false
    }

    private func connect() async {
        guard let url = BackendConfiguration.normalizedURL(address) else { return }
        isConnecting = true
        error = nil
        do {
            try await store.connect(to: url, token: tokenToUse)
            address = url.absoluteString
            token = ""
        } catch {
            self.error = LiveBackend.describe(error)
        }
        isConnecting = false
    }

    /// What you typed, or the saved token when reconnecting.
    private var tokenToUse: String {
        let typed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        return typed.isEmpty ? (BackendConfiguration.token ?? "") : typed
    }

    private var statusText: String {
        switch store.connection {
        case .demo: "Demo mode"
        case .connecting: "Connecting"
        case .connected: "Connected"
        case .offline: "Offline"
        }
    }

    private var statusSymbol: String {
        switch store.connection {
        case .demo: "sparkles"
        case .connecting: "arrow.triangle.2.circlepath"
        case .connected: "checkmark.circle.fill"
        case .offline: "exclamationmark.triangle.fill"
        }
    }

    private var statusColor: Color {
        switch store.connection {
        case .demo: .secondary
        case .connecting: .orange
        case .connected: .green
        case .offline: .red
        }
    }
}
