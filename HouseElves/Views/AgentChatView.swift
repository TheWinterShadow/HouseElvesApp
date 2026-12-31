import SwiftUI

/// A chat with one agent. Each agent has a main chat and can have more: the toolbar opens
/// a new one or switches between them, like chats in any chat app.
struct AgentChatView: View {
    @Environment(AppStore.self) private var store
    /// The chat to open first. The toolbar can switch to another chat with the same agent.
    let threadID: UUID

    @State private var shownThread: UUID?
    @State private var draft = ""
    @State private var pendingFiles: [OutgoingFile] = []
    @State private var showFileChanges = false
    /// The message of yours being edited, when you chose Edit on one.
    @State private var editing: ChatMessage?
    @State private var showVoice = false
    @State private var showChats = false
    @State private var openTask: UUID?
    @State private var scroll = ScrollPosition(edge: .bottom)
    /// True while the chat follows its newest message. Opening a chat, sending, or starting to
    /// type turns it on; scrolling up yourself turns it off, and scrolling back down turns it on.
    /// While it's on, anything that changes the chat's height (a message arriving, a reply that
    /// grows as it animates in, the keyboard) keeps the end in view, so it never stops short.
    @State private var followsNewest = true
    @FocusState private var composerFocused: Bool
    /// How many messages from the end to show. Scroll up to load more.
    @State private var visibleCount = 20
    /// How many more to add each time the user scrolls to the top.
    private static let pageSize = 20

    private var thread: UUID { shownThread ?? threadID }

    var body: some View {
        if let agent = store.owner(of: thread) {
            let allMessages = store.messages(in: thread)
            let messages = Array(allMessages.suffix(visibleCount))
            let hasMore = allMessages.count > visibleCount
            let pending = store.approvals(in: thread)
            let work = store.activeWork(in: thread)
            let streaming = store.drafts[thread]

            VStack(spacing: 0) {
                ScrollView {
                    // Not lazy: lazy rows guess heights they haven't drawn yet, and the guesses
                    // are what made the chat jump while replies streamed in.
                    VStack(alignment: .leading, spacing: 12) {
                        if hasMore {
                            Button {
                                withAnimation(.easeOut(duration: 0.25)) {
                                    visibleCount += Self.pageSize
                                }
                            } label: {
                                HStack {
                                    ProgressView()
                                        .controlSize(.small)
                                    Text("Load earlier messages")
                                        .font(.subheadline)
                                }
                                .padding(.vertical, 8)
                                .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(.secondary)
                        }
                        if allMessages.isEmpty && streaming == nil {
                            EmptyChatHint(agent: agent) { store.send($0, in: thread) }
                        }
                        ForEach(messages) { message in
                            MessageBubble(message: message, chatOwnerID: agent.id)
                                // A reply you watched being written just stays put when it's done.
                                .transition(store.streamedMessageIDs.contains(message.id) ? AnyTransition.identity : .asymmetric(
                                    insertion: .move(edge: .bottom).combined(with: .opacity)
                                        .combined(with: .scale(scale: 0.97, anchor: message.sender == .user
                                                               ? .bottomTrailing : .bottomLeading)),
                                    removal: .opacity))
                        }
                        // Show the full plan view when a plan exists for this thread.
                        ForEach(store.plans(for: thread)) { plan in
                            PlanView(plan: plan)
                                .transition(.opacity)
                        }
                        if let streaming {
                            MessageBubble(message: streaming, chatOwnerID: agent.id, isDraft: true)
                                .transition(.asymmetric(insertion: .opacity, removal: .identity))
                        }
                        ForEach(pending) { approval in
                            ApprovalCard(approval: approval)
                                .transition(.scale(scale: 0.95).combined(with: .opacity))
                        }
                        if let work, streaming == nil {
                            Button {
                                openTask = work.task?.id
                            } label: {
                                StatusLineView(agentName: work.agent.persona.name, text: work.line)
                            }
                            .buttonStyle(.plain)
                            .transition(.opacity.combined(with: .move(edge: .bottom)))
                        }
                    }
                    .padding()
                    // On an iPad or a Mac the chat stays a readable column instead of running edge to edge.
                    .frame(maxWidth: Self.readableWidth)
                    .frame(maxWidth: .infinity)
                    .animation(.spring(duration: 0.4, bounce: 0.2), value: messages.count)
                    .animation(.spring(duration: 0.35), value: pending.count)
                    .animation(.easeInOut(duration: 0.25), value: work?.line)
                    .animation(.easeOut(duration: 0.15), value: streaming == nil)
                }
                .scrollPosition($scroll)
                .defaultScrollAnchor(.bottom, for: .initialOffset)
                .scrollDismissesKeyboard(.interactively)
                .onScrollPhaseChange { oldPhase, newPhase, context in
                    // Only your own scrolling decides whether the chat keeps following.
                    if newPhase == .idle, oldPhase == .interacting || oldPhase == .decelerating {
                        followsNewest = Self.isAtEnd(context.geometry)
                    }
                }
                .onScrollGeometryChange(for: [CGFloat].self) { geometry in
                    [geometry.contentSize.height, geometry.containerSize.height]
                } action: { _, _ in
                    if followsNewest { scrollToBottom() }
                }
                .onChange(of: messages.last?.id) { _, _ in
                    // Your own message always brings you back to the end.
                    if messages.last?.sender == .user { followNewest() }
                }
                .onChange(of: composerFocused) { _, focused in if focused { followNewest() } }
                .onScrollGeometryChange(for: CGFloat.self) { geometry in
                    geometry.contentOffset.y
                } action: { _, offset in
                    if offset < 100 && hasMore {
                        visibleCount += Self.pageSize
                    }
                }

                if !messages.isEmpty && !messages.contains(where: { $0.sender == .user }) {
                    suggestionChips(agent)
                }
                if store.conversation(thread)?.trusted == true {
                    TrustedChatBanner { store.setTrust(false, for: thread) }
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
                inputBar(agent)
            }
            .themedBackground()
            .navigationTitle(chatTitle(agent))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button {
                        showChats = true
                    } label: {
                        Image(systemName: "list.bullet")
                    }
                    .accessibilityLabel("Chats with \(agent.persona.name)")
                    if !store.isDemoMode {
                        Button {
                            showFileChanges = true
                        } label: {
                            Image(systemName: "doc.badge.clock")
                        }
                        .accessibilityLabel("Files changed in this chat")
                    }
                    Button {
                        Task { await startNewChat(with: agent) }
                    } label: {
                        Image(systemName: "square.and.pencil")
                    }
                    .accessibilityLabel("New chat")
                }
            }
            .navigationDestination(item: $openTask) { id in
                TaskDetailView(taskID: id)
            }
            .fullScreenCover(isPresented: $showVoice) {
                VoiceModeView(agentID: thread)
            }
            .sheet(isPresented: $showFileChanges) {
                FileChangesView(threadID: thread)
            }
            .sheet(isPresented: $showChats) {
                ConversationListView(agentID: agent.id, selected: thread) { picked in
                    shownThread = picked
                    showChats = false
                }
                .presentationDetents([.medium, .large])
            }
            .onChange(of: store.editRequest) { _, message in
                guard let message, message.threadID == thread else { return }
                editing = message
                draft = message.text
                composerFocused = true
                store.editRequest = nil
            }
            .onChange(of: thread) { _, _ in
                editing = nil
                draft = ""
                pendingFiles = []
                visibleCount = 20
                scroll = ScrollPosition(edge: .bottom)
                followNewest()
                Task { await store.loadPlans(for: thread) }
            }
            .onAppear {
                // Opening a chat always lands on its newest message, however long the messages
                // take to load and lay out.
                followNewest()
                // Fetch any plans for this thread so they show immediately.
                Task { await store.loadPlans(for: thread) }
            }
            .onChange(of: store.focusComposerRequest, initial: true) { _, wanted in
                // From the Ask Dobby widget: keyboard up once the chat has slid in.
                guard wanted else { return }
                store.focusComposerRequest = false
                Task {
                    try? await Task.sleep(for: .milliseconds(450))
                    composerFocused = true
                }
            }
            .onChange(of: store.openThreadRequest, initial: true) { _, requested in
                // A tapped notification for one of this agent's other chats.
                guard let requested, store.owner(of: requested)?.id == agent.id else { return }
                shownThread = requested
                store.openThreadRequest = nil
            }
            .onChange(of: store.conversation(thread) == nil) { _, gone in
                // The chat you're in was deleted (maybe on another device): go back to the main one.
                if gone && thread != agent.id { shownThread = agent.id }
            }
        } else {
            ProgressView()
        }
    }

    private func chatTitle(_ agent: Agent) -> String {
        guard let chat = store.conversation(thread), !chat.isMain else { return agent.persona.name }
        return chat.title
    }

    private func followNewest() {
        followsNewest = true
        scrollToBottom()
    }

    private func scrollToBottom() {
        // After this update has laid out, so "the bottom" includes what just arrived. No animation:
        // the content is often still growing, and an animated scroll aims at where the end was.
        Task { @MainActor in scroll.scrollTo(edge: .bottom) }
    }

    /// How wide the messages and the composer get on a big screen.
    static let readableWidth: CGFloat = 760

    private static func isAtEnd(_ geometry: ScrollGeometry) -> Bool {
        geometry.contentOffset.y + geometry.containerSize.height >= geometry.contentSize.height - 60
    }

    private func startNewChat(with agent: Agent) async {
        if let id = await store.newConversation(with: agent.id) {
            shownThread = id
        }
    }

    /// Starter prompts until you've sent your first message in this chat.
    private func suggestionChips(_ agent: Agent) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(agent.role.sampleRequests, id: \.self) { request in
                    Button(request) { store.send(request, in: thread) }
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.capsule)
                        .tint(agent.role.tint)
                        .font(.subheadline)
                }
            }
            .padding(.horizontal)
            .padding(.vertical, 6)
        }
    }

    private func inputBar(_ agent: Agent) -> some View {
        let canSend = !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !pendingFiles.isEmpty
        // While an elf is writing or working for this chat, the button stops it (as in other chat apps).
        let working = store.isWorking(in: thread)
        return VStack(spacing: 6) {
            if let mentions = mentionSuggestions(for: agent), !mentions.isEmpty {
                // Typing "@" offers the other elves; the one you pick answers in this chat.
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(mentions) { elf in
                            Button {
                                completeMention(with: elf)
                            } label: {
                                Label("@\(elf.persona.name)", systemImage: elf.persona.avatarSymbol)
                                    .font(.subheadline)
                            }
                            .buttonStyle(.bordered)
                            .buttonBorderShape(.capsule)
                            .tint(elf.role.tint)
                        }
                    }
                    .padding(.horizontal)
                }
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            if editing != nil {
                HStack {
                    Label("Editing your message. Everything after it will be redone.", systemImage: "pencil")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Cancel") {
                        editing = nil
                        draft = ""
                    }
                    .font(.caption.weight(.semibold))
                }
                .padding(.horizontal)
            }
            if !pendingFiles.isEmpty {
                PendingFilesBar(files: $pendingFiles)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            HStack(alignment: .bottom, spacing: 8) {
                if composerFocused {
                    Button {
                        composerFocused = false
                    } label: {
                        Image(systemName: "keyboard.chevron.compact.down")
                            .font(.title3.weight(.semibold))
                            .frame(width: 40, height: 40)
                            .glassEffect(.regular.interactive(), in: .circle)
                    }
                    .buttonStyle(.plain)
                    .tint(agent.role.tint)
                    .accessibilityLabel("Hide keyboard")
                    .transition(.scale.combined(with: .opacity))
                } else {
                    AttachMenu(files: $pendingFiles, tint: agent.role.tint)
                        .transition(.scale.combined(with: .opacity))
                }

                TextField("Message \(agent.persona.name)", text: $draft, axis: .vertical)
                    .lineLimit(1...5)
                    .focused($composerFocused)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .glassEffect(.regular, in: .rect(cornerRadius: 22))

                Button {
                    if canSend { send() } else if working { store.stop(in: thread) } else { showVoice = true }
                } label: {
                    Image(systemName: canSend ? "arrow.up" : working ? "stop.fill" : "waveform")
                        .font(.title3.weight(.bold))
                        .contentTransition(.symbolEffect(.replace))
                        .frame(width: 40, height: 40)
                        .foregroundStyle(.white)
                        .background(agent.role.tint.gradient, in: .circle)
                }
                .buttonStyle(.plain)
                // With a keyboard (iPad or Mac), Command-Return sends; Return alone starts a new line.
                .keyboardShortcut(.return, modifiers: .command)
                .sensoryFeedback(.impact(weight: .light), trigger: messages(in: thread).count)
                .accessibilityLabel(canSend ? "Send" : working ? "Stop" : "Voice mode")
            }
            .padding(.horizontal)
        }
        .padding(.vertical, 8)
        .frame(maxWidth: Self.readableWidth)
        .frame(maxWidth: .infinity)
        .animation(.snappy, value: canSend)
        .animation(.snappy, value: composerFocused)
        .animation(.snappy, value: pendingFiles.count)
    }

    private func messages(in thread: UUID) -> [ChatMessage] { store.messages(in: thread) }

    /// The "@na" being typed at the end of the message, without the @.
    private var mentionPrefix: String? {
        guard let last = draft.split(separator: " ", omittingEmptySubsequences: false).last,
              last.hasPrefix("@") else { return nil }
        return String(last.dropFirst())
    }

    private func mentionSuggestions(for owner: Agent) -> [Agent]? {
        guard let prefix = mentionPrefix?.lowercased() else { return nil }
        return store.specialists.filter {
            $0.id != owner.id && (prefix.isEmpty || $0.persona.name.lowercased().hasPrefix(prefix))
        }
    }

    private func completeMention(with elf: Agent) {
        guard let prefix = mentionPrefix else { return }
        draft = String(draft.dropLast(prefix.count + 1)) + "@\(elf.persona.name) "
    }

    private func send() {
        let text = draft
        let files = pendingFiles
        if let editing, editing.threadID == thread {
            // Editing: the old message and everything after it go, and this replaces it.
            store.resend(editing, as: text.trimmingCharacters(in: .whitespacesAndNewlines))
            self.editing = nil
        } else {
            store.send(text, in: thread, attachments: files)
        }
        draft = ""
        pendingFiles = []
        // The keyboard can still be holding an autocorrect suggestion or dictation that it
        // writes back into the field right after this. Clear again once it has.
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(80))
            if draft == text || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || text.hasPrefix(draft) || draft.hasPrefix(text) {
                draft = ""
            }
        }
    }
}

/// An agent's chats. Tap to open one, swipe to delete.
struct ConversationListView: View {
    @Environment(AppStore.self) private var store
    let agentID: UUID
    let selected: UUID
    let onPick: (UUID) -> Void

    @State private var deleting: Conversation?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button {
                        Task {
                            if let id = await store.newConversation(with: agentID) { onPick(id) }
                        }
                    } label: {
                        Label("New chat", systemImage: "square.and.pencil")
                    }
                }
                Section {
                    ForEach(store.conversations(for: agentID)) { chat in
                        Button {
                            onPick(chat.id)
                        } label: {
                            row(chat)
                        }
                        .buttonStyle(.plain)
                        .swipeActions {
                            Button(chat.isMain ? "Clear" : "Delete", systemImage: "trash", role: .destructive) {
                                deleting = chat
                            }
                        }
                        .contextMenu {
                            if !store.projects.isEmpty {
                                Menu("Project", systemImage: "folder") {
                                    ForEach(store.projects) { project in
                                        Button {
                                            Task { await store.moveChat(chat.id, toProject: project.id) }
                                        } label: {
                                            if chat.projectID == project.id {
                                                Label(project.name, systemImage: "checkmark")
                                            } else {
                                                Text(project.name)
                                            }
                                        }
                                    }
                                    if chat.projectID != nil {
                                        Button("No project", systemImage: "folder.badge.minus") {
                                            Task { await store.moveChat(chat.id, toProject: nil) }
                                        }
                                    }
                                }
                            }
                        }
                    }
                } footer: {
                    Text("Each chat is separate. What you tell an elf in one chat stays in that chat; only lessons and standing instructions they save carry over. Deleting a chat removes its messages from your server.")
                }
            }
            .themedBackground()
            .task { try? await store.loadProjects() }
            .navigationTitle("Chats")
            .navigationBarTitleDisplayMode(.inline)
            .alert(deleting?.isMain == true ? "Clear the main chat?" : "Delete this chat?",
                   isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                   presenting: deleting) { chat in
                Button(chat.isMain ? "Clear" : "Delete", role: .destructive) {
                    Task { await store.deleteConversation(chat.id) }
                }
                Button("Cancel", role: .cancel) {}
            } message: { _ in
                Text("Its messages are deleted for good. Long-term memory isn't affected.")
            }
        }
    }

    private func row(_ chat: Conversation) -> some View {
        let last = store.messages(in: chat.id).last
        return HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(chat.title)
                    .font(.body.weight(chat.id == selected ? .semibold : .regular))
                    .lineLimit(1)
                if let project = store.projects.first(where: { $0.id == chat.projectID }) {
                    Label(project.name, systemImage: "folder")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                if let last {
                    Text(MarkdownText.plain(last.text))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer()
            if let last {
                Text(last.date, style: .relative)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            if chat.id == selected {
                Image(systemName: "checkmark").foregroundStyle(Color.accentColor)
            }
        }
        .contentShape(Rectangle())
    }
}

// MARK: - Pieces

struct MessageBubble: View {
    @Environment(AppStore.self) private var store
    let message: ChatMessage
    @State private var showingTrace = false
    /// The agent whose chat this is. Others who speak here get a name tag.
    var chatOwnerID: UUID? = nil
    /// Still being written: no trace or menu yet, since the message doesn't exist on the server.
    var isDraft = false
    @AppStorage("showUsageUnderReplies") private var showUsage = true
    @Environment(\.theme) private var theme

    /// Rounded all round except a small "tail" corner on the speaker's side.
    private func bubbleShape(mine: Bool) -> UnevenRoundedRectangle {
        let big = theme.bubbleRadius, tail: CGFloat = 6
        return UnevenRoundedRectangle(topLeadingRadius: big, bottomLeadingRadius: mine ? big : tail,
                                      bottomTrailingRadius: mine ? tail : big, topTrailingRadius: big)
    }

    private var userFill: AnyShapeStyle {
        theme.isClassic ? AnyShapeStyle(Color.accentColor.gradient)
            : AnyShapeStyle(LinearGradient(colors: theme.userBubble, startPoint: .topLeading, endPoint: .bottomTrailing))
    }

    var body: some View {
        if isDraft {
            bubble
        } else {
            finishedBubble
        }
    }

    private var finishedBubble: some View {
        bubble
            .contentShape(Rectangle())
            .onTapGesture { showingTrace = true }
            .contextMenu {
                Button("How this was made", systemImage: "point.3.connected.trianglepath.dotted") { showingTrace = true }
                Button("Copy", systemImage: "doc.on.doc") { UIPasteboard.general.string = message.text }
                if message.sender == .user, !message.text.isEmpty, !store.isWorking(in: message.threadID) {
                    Button("Edit", systemImage: "pencil") { store.editRequest = message }
                }
                if store.canRetry(message) {
                    Button("Retry", systemImage: "arrow.clockwise") { store.retry(in: message.threadID) }
                }
            }
            .sheet(isPresented: $showingTrace) {
                MessageTraceView(message: message)
                    .presentationDetents([.medium, .large])
            }
    }

    @ViewBuilder private var bubble: some View {
        switch message.sender {
        case .user:
            HStack {
                Spacer(minLength: 48)
                VStack(alignment: .trailing, spacing: 6) {
                    if !message.attachments.isEmpty {
                        AttachmentsView(attachments: message.attachments, alignTrailing: true)
                    }
                    if !message.text.isEmpty {
                        Text(message.text)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                            .background(userFill, in: bubbleShape(mine: true))
                            .foregroundStyle(theme.userText)
                            .shadow(color: theme.isClassic ? .clear : theme.userBubble[0].opacity(0.25), radius: 8, y: 3)
                    }
                }
            }
        case .agent(let id):
            HStack(alignment: .top, spacing: 10) {
                if let agent = store.agent(id) {
                    AvatarView(agent: agent, size: 28)
                        .padding(4)
                }
                VStack(alignment: .leading, spacing: 6) {
                    // Name tag when someone else answers in this agent's chat.
                    if let agent = store.agent(id), id != (chatOwnerID ?? message.threadID) {
                        Text(agent.persona.name)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(agent.role.tint)
                    }
                    if !message.text.isEmpty {
                        MarkdownText(text: message.text)
                            .textSelection(.enabled)
                    }
                    if !message.attachments.isEmpty {
                        AttachmentsView(attachments: message.attachments)
                    }
                    if showUsage, let usage = message.usage {
                        Text(usage.line)
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.tertiary)
                            .padding(.leading, 6)
                    }
                }
                Spacer(minLength: 48)
            }
        }
    }
}

/// The small "what it's doing now" line, with a gently pulsing typing indicator.
/// Tap to open the full log.
struct StatusLineView: View {
    let agentName: String
    let text: String

    var body: some View {
        HStack(spacing: 8) {
            TypingDots()
            Text("\(agentName) is \(text)")
                .font(.footnote)
                .italic()
                .foregroundStyle(.secondary)
                .contentTransition(.opacity)
            Image(systemName: "chevron.right")
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.thinMaterial, in: .capsule)
        .contentShape(Rectangle())
    }
}

/// Three dots that rise and fall in turn.
struct TypingDots: View {

    var body: some View {
        TimelineView(.animation) { context in
            let time = context.date.timeIntervalSinceReferenceDate
            HStack(spacing: 3) {
                ForEach(0..<3) { index in
                    let wave = sin(time * 6 - Double(index) * 0.8)
                    Circle()
                        .frame(width: 5, height: 5)
                        .opacity(0.35 + 0.65 * max(wave, 0))
                        .offset(y: -2.5 * max(wave, 0))
                }
            }
            .foregroundStyle(.secondary)
        }
        .frame(width: 22, height: 10)
        .accessibilityHidden(true)
    }
}

/// Inline approval. Approving here or from the push notification resolves the same server-side record.
struct ApprovalCard: View {
    @Environment(AppStore.self) private var store
    @Environment(\.theme) private var theme
    let approval: Approval

    private var cardFill: AnyShapeStyle {
        switch theme.kind {
        case .classic: AnyShapeStyle(Color.orange.opacity(0.12))
        case .storybook: AnyShapeStyle(Color(hex: 0xFFF6E6))
        case .bubbly: AnyShapeStyle(Color.white)
        case .nightSky: AnyShapeStyle(Color(hex: 0xFFC56B).opacity(0.08))
        case .glass: AnyShapeStyle(.regularMaterial)
        }
    }

    private var cardBorder: Color {
        switch theme.kind {
        case .classic: .orange.opacity(0.4)
        case .storybook: Color(hex: 0xD9A441)
        case .bubbly: Color(hex: 0xFFD93D)
        case .nightSky: Color(hex: 0xFFC56B).opacity(0.5)
        case .glass: .white.opacity(0.9)
        }
    }

    private var cardStroke: StrokeStyle {
        switch theme.kind {
        case .storybook: StrokeStyle(lineWidth: 2, dash: [6, 4])
        case .bubbly: StrokeStyle(lineWidth: 3)
        default: StrokeStyle(lineWidth: 1)
        }
    }

    @State private var confirmingFaceID = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label(approval.tier.title, systemImage: approval.requiresFaceID ? "faceid" : "hand.raised.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(approval.tier.color)
                Spacer()
                if let agent = store.agent(approval.agentID) {
                    Text(agent.persona.name)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            if let proposed = approval.proposedAgent {
                HStack(spacing: 12) {
                    AvatarView(agent: proposed, size: 44)
                        .padding(4)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(approval.action).font(.headline)
                        Text("\(proposed.persona.name) · \(proposed.role.title)")
                            .font(.subheadline)
                        Text("Tools: \(proposed.role.toolSummary)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            } else {
                Text(approval.action).font(.headline)
                Text(approval.detail).font(.subheadline).foregroundStyle(.secondary)
            }
            HStack {
                Button(approval.proposedAgent == nil ? "Deny" : "Not now", role: .destructive) {
                    store.resolve(approval, approved: false)
                }
                .buttonStyle(.bordered)
                Spacer()
                Button(action: approve) {
                    Label(approval.proposedAgent != nil ? "Create" : approval.requiresFaceID ? "Approve with Face ID" : "Approve",
                          systemImage: approval.requiresFaceID ? "faceid" : "checkmark")
                }
                .buttonStyle(.borderedProminent)
            }
            if approval.canTrustChat {
                // Like "allow for this chat" in other assistants: approve this and stop asking here.
                Button {
                    store.resolve(approval, approved: true, trustChat: true)
                } label: {
                    Label("Approve and trust this chat", systemImage: "checkmark.shield")
                        .font(.subheadline)
                }
                .buttonStyle(.borderless)
                .frame(maxWidth: .infinity, alignment: .trailing)
                .accessibilityHint("Later risky actions in this chat go ahead without asking. Face ID ones still ask.")
            }
        }
        .padding()
        .background(cardFill, in: .rect(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(cardBorder, style: cardStroke))
        .shadow(color: theme.isClassic ? .clear : theme.accent.opacity(0.12), radius: 10, y: 4)
        .alert("Face ID (mock)", isPresented: $confirmingFaceID) {
            Button("Simulate success") { store.resolve(approval, approved: true) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The real app checks Face ID here before approving.")
        }
    }

    private func approve() {
        if approval.requiresFaceID {
            confirmingFaceID = true
        } else {
            store.resolve(approval, approved: true)
        }
    }
}

/// Shown above the message box while a chat is trusted, with the way out.
struct TrustedChatBanner: View {
    let stop: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "checkmark.shield.fill")
                .foregroundStyle(.green)
            Text("Trusted: risky actions here go ahead without asking. Face ID ones still ask.")
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer(minLength: 4)
            Button("Stop", action: stop)
                .font(.caption.weight(.semibold))
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .controlSize(.small)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.green.opacity(0.08), in: .rect(cornerRadius: 12))
        .frame(maxWidth: AgentChatView.readableWidth)
        .padding(.horizontal)
        .frame(maxWidth: .infinity)
    }
}

struct EmptyChatHint: View {
    let agent: Agent
    let onPick: (String) -> Void

    var body: some View {
        VStack(spacing: 14) {
            AvatarView(agent: agent, size: 72)
                .padding(.top, 32)
            Text("Ask \(agent.persona.name) anything")
                .font(.headline)
            Text(agent.role.title)
                .font(.subheadline)
                .foregroundStyle(.secondary)
            VStack(spacing: 8) {
                ForEach(agent.role.sampleRequests, id: \.self) { request in
                    Button(request) { onPick(request) }
                        .buttonStyle(.bordered)
                        .tint(agent.role.tint)
                }
            }
            .padding(.top, 6)
        }
        .frame(maxWidth: .infinity)
        .padding(.bottom, 24)
    }
}
