import SwiftUI

/// The front door: the orchestrator in the middle, specialists around it.
/// Specialists appear here as the orchestrator creates them.
/// Tap an elf to chat with it; long-press to see its tasks.
struct HomeView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.theme) private var theme

    @State private var path: [UUID] = []
    @State private var tasksFor: Agent?
    @State private var searching = false

    /// Past this many specialists the ring gets crowded, so they move to a grid.
    private let ringLimit = 8

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                if store.specialists.count > ringLimit {
                    gridLayout
                } else {
                    ringLayout
                }
            }
            .background {
                if theme.isClassic {
                    LinearGradient(colors: [Color.purple.opacity(colorScheme == .dark ? 0.28 : 0.14), Color.clear],
                                   startPoint: .top, endPoint: .bottom)
                        .ignoresSafeArea()
                } else {
                    ThemeBackground().ignoresSafeArea()
                }
            }
            .overlay {
                if store.agents.isEmpty {
                    if case let .offline(reason) = store.connection {
                        ContentUnavailableView("Can't reach your server", systemImage: "wifi.slash",
                                               description: Text(reason))
                    } else {
                        ProgressView("Connecting to the homelab")
                    }
                }
            }
            .animation(.spring(duration: 0.5), value: store.specialists.map(\.id))
            // No title on the home screen, just the section buttons: the space goes to the elves.
            .navigationBarTitleDisplayMode(.inline)
            .sectionSwitcher()
            .toolbar {
                if !store.isDemoMode {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("Search chats", systemImage: "magnifyingglass") { searching = true }
                            .keyboardShortcut("f", modifiers: .command)
                    }
                }
            }
            .sheet(isPresented: $searching) { SearchView() }
            .onChange(of: store.openThreadRequest) { _, _ in openRequestedChat() }
            // A chat the server just made (the morning check-in) may arrive a moment after the request.
            .onChange(of: store.conversations.count) { _, _ in openRequestedChat() }
            .navigationDestination(for: UUID.self) { id in
                AgentChatView(threadID: id)
            }
            .sheet(item: $tasksFor) { agent in
                AgentTasksSheet(agentID: agent.id)
                    .presentationDetents([.medium, .large])
            }
        }
    }

    private var ringLayout: some View {
        GeometryReader { geo in
            let center = CGPoint(x: geo.size.width / 2, y: geo.size.height / 2)
            // An oval, not a circle: phones are tall and narrow. Sideways, an elf's label (110pt)
            // must stay on screen; up and down, it must clear Dobby's avatar and name.
            // On a wide iPad or Mac window the oval is capped by the height too, or the top and
            // bottom elves land outside the window.
            let maxUpDown = max(geo.size.height / 2 - 60, 96)
            let upDown = min(max(geo.size.width / 2 - 58, min(geo.size.height / 2 - 70, 175)), maxUpDown)
            let across = min(max(geo.size.width / 2 - 58, 96), upDown * 1.6)
            let others = store.specialists
            let count = max(others.count, 1)
            let offset = count.isMultiple(of: 2) ? 180.0 / Double(count) : 0

            ZStack {
                // The orbit the elves sit on.
                if !others.isEmpty {
                    Ellipse()
                        .strokeBorder(theme.accent.opacity(theme.isClassic ? 0.15 : 0.3),
                                      style: StrokeStyle(lineWidth: 1.5, dash: theme.kind == .storybook ? [6, 6] : []))
                        .frame(width: across * 2, height: upDown * 2)
                        .position(center)
                }
                ForEach(Array(others.enumerated()), id: \.element.id) { index, agent in
                    let angle = Angle.degrees(Double(index) / Double(count) * 360 - 90 + offset)
                    node(agent, size: 64)
                        .position(x: center.x + across * cos(angle.radians),
                                  y: center.y + upDown * sin(angle.radians))
                        .transition(.scale.combined(with: .opacity))
                }
                if let orchestrator = store.orchestrator {
                    node(orchestrator, size: 96)
                        .position(center)
                    if others.isEmpty {
                        Text("Ask \(orchestrator.persona.name) for help and new elves join as they're needed.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: 260)
                            .position(x: center.x, y: center.y + 130)
                    }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 20)
    }

    private var gridLayout: some View {
        ScrollView {
            VStack(spacing: 28) {
                if let orchestrator = store.orchestrator {
                    node(orchestrator, size: 104)
                        .padding(.top, 16)
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 104), spacing: 12)], spacing: 24) {
                    ForEach(store.specialists) { agent in
                        node(agent, size: 64)
                            .transition(.scale.combined(with: .opacity))
                    }
                }
                .padding(.horizontal, 24)
            }
            .padding(.bottom, 24)
        }
    }

    private func node(_ agent: Agent, size: CGFloat) -> some View {
        Button {
            path.append(latestChat(with: agent))
        } label: {
            nodeLabel(agent, size: size)
        }
        .buttonStyle(PressableStyle())
        .contextMenu {
            Button("Open chat", systemImage: "bubble.left") { path.append(latestChat(with: agent)) }
            Button("New chat", systemImage: "square.and.pencil") {
                Task {
                    if let id = await store.newConversation(with: agent.id) { path.append(id) }
                }
            }
            Button("Tasks", systemImage: "checklist") { tasksFor = agent }
        }
        .modifier(Floating(seed: Double(abs(agent.id.hashValue % 1000)) / 1000 * .pi * 2))
    }

    private func openRequestedChat() {
        guard let threadID = store.openThreadRequest, store.owner(of: threadID) != nil else { return }
        path = [threadID]
        store.openThreadRequest = nil
    }

    /// The chat with this elf you used most recently (its main chat if there's no other).
    private func latestChat(with agent: Agent) -> UUID {
        store.conversations(for: agent.id).first?.id ?? agent.id
    }

    private func nodeLabel(_ agent: Agent, size: CGFloat) -> some View {
        VStack(spacing: 6) {
            AvatarView(agent: agent, size: size)
                .padding(.bottom, 4)
            Text(agent.persona.name)
                .font(size > 80 ? .headline : .subheadline.weight(.semibold))
                .fontDesign(size > 80 ? theme.titleDesign : nil)
                .foregroundStyle(size > 80 && !theme.isClassic ? theme.accent : .primary)
            Text(agent.statusLine ?? agent.role.title)
                .font(.caption)
                .italic()
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(width: 110)
        .contentShape(Rectangle())
        .contentTransition(.opacity)
        .animation(.default, value: agent.statusLine)
    }
}

/// Scales down a little while pressed, and springs back.
struct PressableStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.92 : 1)
            .animation(.spring(duration: 0.25, bounce: 0.4), value: configuration.isPressed)
    }
}

/// A slow, gentle bob, each elf on its own beat, so the home screen feels alive.
struct Floating: ViewModifier {
    let seed: Double
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Set while Home is hidden behind another section, so the elves stop bobbing there.
    @Environment(\.frozenTime) private var frozen

    func body(content: Content) -> some View {
        if reduceMotion {
            content
        } else {
            TimelineView(.animation(minimumInterval: 1 / 30, paused: frozen)) { context in
                let time = context.date.timeIntervalSinceReferenceDate
                content.offset(y: sin(time * 0.9 + seed) * 3)
            }
        }
    }
}

/// Long-press sheet: one agent's tasks.
struct AgentTasksSheet: View {
    @Environment(AppStore.self) private var store
    let agentID: UUID

    var body: some View {
        NavigationStack {
            List {
                ForEach(store.tasks(for: agentID)) { task in
                    NavigationLink(value: task.id) {
                        TaskRow(task: task)
                    }
                }
            }
            .overlay {
                if store.tasks(for: agentID).isEmpty {
                    ContentUnavailableView("Nothing yet", systemImage: "tray",
                                           description: Text("No tasks for this agent."))
                }
            }
            .navigationTitle("\(store.agent(agentID)?.persona.name ?? "Agent")'s tasks")
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(for: UUID.self) { id in
                TaskDetailView(taskID: id)
            }
        }
    }
}
