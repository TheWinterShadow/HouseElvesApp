import Foundation
import Observation
import UIKit

/// App-wide state, fed by whatever `BackendClient` is plugged in.
@Observable
final class AppStore {
    private(set) var agents: [Agent] = []
    private(set) var tasks: [AgentTask] = []
    private(set) var messages: [ChatMessage] = []
    private(set) var approvals: [Approval] = []
    private(set) var conversations: [Conversation] = []
    private(set) var plans: [Plan] = []

    /// Demo mode, or how the link to your server is doing.
    private(set) var connection: ConnectionState = .demo
    /// A request to the server that failed, to show once and clear.
    var problem: String?

    /// True when no server is saved and the mock backend is running.
    private(set) var isDemoMode: Bool

    /// Goes up by one each time you approve something, which plays the theme's celebration.
    private(set) var celebrations = 0

    /// Set when a notification is tapped; the UI opens this chat and clears it.
    var openThreadRequest: UUID?
    /// Set by the Ask Dobby widget: the chat that opens puts the keyboard up, then clears it.
    var focusComposerRequest = false
    @ObservationIgnored private var pendingAsk = false

    /// Replies being written right now, by chat: shown as a growing bubble until the real message lands.
    private(set) var drafts: [UUID: ChatMessage] = [:]
    /// Messages that replaced a draft on screen, so they appear in place instead of animating in.
    @ObservationIgnored private(set) var streamedMessageIDs: Set<UUID> = []
    /// Your messages shown the moment you send them, waiting for the server's copy to replace them.
    @ObservationIgnored private var unconfirmed: [UUID: (threadID: UUID, text: String)] = [:]
    /// When the iPhone-data snapshot last went to the server.
    @ObservationIgnored private var lastPhoneSnapshot: Date?

    @ObservationIgnored private var backend: any BackendClient
    @ObservationIgnored private var eventLoop: Task<Void, Never>?
    @ObservationIgnored private var backgroundWork: UIBackgroundTaskIdentifier = .invalid

    /// Uses the saved server, or demo mode when there is none.
    init() {
        let choice = BackendConfiguration.makeClient()
        self.backend = choice.client
        self.isDemoMode = choice.isDemo
    }

    init(backend: any BackendClient, isDemoMode: Bool) {
        self.backend = backend
        self.isDemoMode = isDemoMode
    }

    func start() async {
        guard eventLoop == nil else { return }
        let backend = self.backend
        eventLoop = Task {
            for await event in backend.events() {
                apply(event)
            }
        }
    }

    // MARK: Switching servers

    /// Checks the server and token, saves them, and loads everything from the server.
    func connect(to url: URL, token: String) async throws {
        try await LiveBackend.check(baseURL: url, token: token)
        BackendConfiguration.save(url: url, token: token)
        replaceBackend(with: LiveBackend(baseURL: url, token: token), isDemo: false)
    }

    /// Forgets the server on this phone. Nothing on the server is deleted.
    func useDemoMode() {
        BackendConfiguration.forget()
        replaceBackend(with: MockBackend(), isDemo: true)
    }

    private func replaceBackend(with newBackend: any BackendClient, isDemo: Bool) {
        eventLoop?.cancel()
        eventLoop = nil
        agents = []
        tasks = []
        messages = []
        approvals = []
        conversations = []
        plans = []
        backend = newBackend
        backend.setAppActive(isAppActive)
        isDemoMode = isDemo
        connection = isDemo ? .demo : .connecting
        Task { await start() }
    }

    // MARK: Queries

    var orchestrator: Agent? { agents.first { $0.role.isOrchestrator } }
    var specialists: [Agent] { agents.filter { !$0.role.isOrchestrator } }

    func agent(_ id: UUID) -> Agent? { agents.first { $0.id == id } }
    func task(_ id: UUID) -> AgentTask? { tasks.first { $0.id == id } }
    func tasks(for agentID: UUID) -> [AgentTask] { tasks.filter { $0.agentID == agentID } }
    func messages(in threadID: UUID) -> [ChatMessage] { messages.filter { $0.threadID == threadID } }
    func approval(for taskID: UUID) -> Approval? { approvals.first { $0.taskID == taskID } }

    /// Plans for a chat, newest first.
    func plans(for threadID: UUID) -> [Plan] {
        plans.filter { $0.threadID == threadID }.sorted { $0.createdAt > $1.createdAt }
    }

    /// The most recent plan for a chat, if any.
    func latestPlan(for threadID: UUID) -> Plan? {
        plans(for: threadID).first
    }

    func conversation(_ id: UUID) -> Conversation? { conversations.first { $0.id == id } }

    /// The agent a chat is with. An agent's main chat has the agent's own id.
    func owner(of threadID: UUID) -> Agent? {
        agent(conversation(threadID)?.agentID ?? threadID)
    }

    /// An agent's chats, most recently used first, main chat included.
    func conversations(for agentID: UUID) -> [Conversation] {
        conversations.filter { $0.agentID == agentID && !$0.hidden }.sorted { $0.updatedAt > $1.updatedAt }
    }

    /// Approvals to show inline in a chat: ones raised from this chat, or by work running in it.
    /// A message of yours you chose Edit on; the chat puts its text in the message box.
    var editRequest: ChatMessage?

    /// Send an edited message: it and everything after it are taken back, and the new text goes.
    func resend(_ message: ChatMessage, as text: String) {
        resend(in: message.threadID, messageID: message.id, text: text)
    }

    /// Take back the latest reply and ask again.
    func retry(in threadID: UUID) {
        resend(in: threadID, messageID: nil, text: nil)
    }

    private func resend(in threadID: UUID, messageID: UUID?, text: String?) {
        let backend = self.backend
        Task {
            do {
                try await backend.resend(in: threadID, messageID: messageID, text: text)
            } catch {
                problem = "Couldn't send it again. \(LiveBackend.describe(error))"
            }
        }
    }

    /// The newest message in its chat is this reply, with a message of yours before it to retry.
    func canRetry(_ message: ChatMessage) -> Bool {
        guard case .agent = message.sender else { return false }
        let chat = messages(in: message.threadID)
        return chat.last?.id == message.id && chat.contains { $0.sender == .user } && !isWorking(in: message.threadID)
    }

    /// Something is going on for this chat that Stop would cut off.
    func isWorking(in threadID: UUID) -> Bool {
        drafts[threadID] != nil || activeWork(in: threadID) != nil || !approvals(in: threadID).isEmpty
    }

    /// The Stop button. The server answers with "Stopped." in the chat and the elves going idle.
    func stop(in threadID: UUID) {
        drafts[threadID] = nil
        let backend = self.backend
        Task {
            do {
                try await backend.stop(in: threadID)
            } catch {
                problem = "Couldn't stop it. \(LiveBackend.describe(error))"
            }
        }
    }

    func approvals(in threadID: UUID) -> [Approval] {
        let taskIDs = Set(tasks.filter { $0.threadID == threadID }.map(\.id))
        return approvals.filter { $0.threadID == threadID || ($0.taskID.map(taskIDs.contains) ?? false) }
    }

    /// What is happening right now in a chat, for the italic status line.
    func activeWork(in threadID: UUID) -> (agent: Agent, line: String, task: AgentTask?)? {
        // Work Dobby handed off from this chat: show what the teammate is doing right now.
        for task in tasks where task.originThreadID == threadID && task.state == .running {
            if let worker = agent(task.agentID), worker.status == .working, let line = worker.statusLine {
                return (worker, line, task)
            }
        }
        for task in tasks where task.threadID == threadID && task.state == .running {
            if let worker = agent(task.agentID), worker.status == .working, let line = worker.statusLine {
                return (worker, line, task)
            }
        }
        // The agent itself, but only while it's working on something in this chat (or nowhere in
        // particular), so a teammate busy elsewhere doesn't look busy here.
        if let own = owner(of: threadID), own.status == .working, let line = own.statusLine {
            let busyElsewhere = tasks.contains { $0.agentID == own.id && $0.state == .running && $0.threadID != threadID }
            let busyHere = tasks.contains { $0.agentID == own.id && $0.state == .running && $0.threadID == threadID }
            if busyHere || !busyElsewhere {
                return (own, line, nil)
            }
        }
        return nil
    }

    // MARK: Actions

    func send(_ text: String, in threadID: UUID, attachments: [OutgoingFile] = []) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty || !attachments.isEmpty else { return }
        // Shown at once, not after the round trip to the server. With a live server, its copy
        // replaces this one in place when it arrives.
        let local = ChatMessage(id: UUID(), threadID: threadID, sender: .user, text: trimmed, date: .now)
        messages.append(local)
        if backend.echoesUserMessages {
            unconfirmed[local.id] = (threadID, trimmed)
        }
        let backend = self.backend
        Task {
            do {
                if attachments.isEmpty {
                    try await backend.send(trimmed, in: threadID)
                } else {
                    try await backend.send(trimmed, in: threadID, attachments: attachments)
                }
            } catch {
                unconfirmed[local.id] = nil
                messages.removeAll { $0.id == local.id }
                problem = "Your message didn't send. \(LiveBackend.describe(error))"
            }
        }
    }

    // MARK: Files

    @ObservationIgnored private var fileCache: [UUID: Data] = [:]

    /// A shared file's bytes, fetched once and kept for this session.
    func data(for attachment: Attachment) async -> Data? {
        if let cached = fileCache[attachment.id] { return cached }
        guard let data = try? await backend.fileData(attachment) else { return nil }
        if fileCache.count > 60 { fileCache.removeAll() }
        fileCache[attachment.id] = data
        return data
    }

    /// The file saved to a temporary place on the phone, for Quick Look and sharing.
    func localCopy(of attachment: Attachment) async -> URL? {
        guard let data = await data(for: attachment) else { return nil }
        let folder = FileManager.default.temporaryDirectory.appending(path: attachment.id.uuidString)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appending(path: attachment.name)
        do {
            try data.write(to: url)
            return url
        } catch {
            return nil
        }
    }

    // MARK: Voice

    func voiceCapabilities() async -> VoiceCapabilities { await backend.voiceCapabilities() }
    func transcribe(_ audio: Data, mimeType: String) async throws -> String {
        try await backend.transcribe(audio, mimeType: mimeType)
    }
    func speech(for text: String) async throws -> Data { try await backend.speech(for: text) }

    func resolve(_ approval: Approval, approved: Bool, trustChat: Bool = false) {
        resolve(approvalID: approval.id, approved: approved, trustChat: trustChat)
    }

    /// Used by the in-app card and by notification actions alike.
    func resolve(approvalID: UUID, approved: Bool, trustChat: Bool = false) {
        guard approvals.contains(where: { $0.id == approvalID }) else { return }
        approvals.removeAll { $0.id == approvalID }
        if approved { celebrations += 1 }
        NotificationManager.shared.clear(approvalID: approvalID)
        let backend = self.backend
        Task {
            do {
                try await backend.resolve(approvalID: approvalID, approved: approved, trustChat: trustChat)
            } catch {
                problem = "Your answer didn't reach the server. \(LiveBackend.describe(error))"
            }
        }
    }

    /// "Trust this chat" and "Stop trusting".
    func setTrust(_ trusted: Bool, for conversationID: UUID) {
        guard var chat = conversation(conversationID) else { return }
        chat.trusted = trusted
        upsert(chat)
        let backend = self.backend
        Task {
            do {
                upsert(try await backend.setTrust(trusted, for: chat))
            } catch {
                chat.trusted = !trusted
                upsert(chat)
                problem = "That didn't reach the server. \(LiveBackend.describe(error))"
            }
        }
    }

    func updatePersona(_ persona: Persona, for agentID: UUID) {
        if let index = agents.firstIndex(where: { $0.id == agentID }) {
            agents[index].persona = persona
        }
        let backend = self.backend
        Task {
            do {
                try await backend.updatePersona(persona, for: agentID)
            } catch {
                problem = "The change didn't save on the server. \(LiveBackend.describe(error))"
            }
        }
    }

    // MARK: Starting over (the UI confirms twice before calling these)

    // MARK: Chats

    /// Opens a new chat with an agent and returns its id. Older chats are kept.
    func newConversation(with agentID: UUID, projectID: UUID? = nil) async -> UUID? {
        do {
            let chat = if let projectID {
                try await backend.newConversation(with: agentID, projectID: projectID)
            } else {
                try await backend.newConversation(with: agentID)
            }
            upsert(chat)
            return chat.id
        } catch {
            problem = "Couldn't start a new chat. \(LiveBackend.describe(error))"
            return nil
        }
    }

    /// Deletes a chat and everything in it. An agent's main chat is emptied instead.
    func deleteConversation(_ id: UUID) async {
        do {
            try await backend.deleteConversation(id)
            removeConversation(id)
        } catch {
            problem = "Couldn't delete that chat. \(LiveBackend.describe(error))"
        }
    }

    func memoryEntries(of agentID: UUID? = nil) async throws -> [MemoryEntry] {
        try await backend.memoryEntries(of: agentID)
    }

    /// Starts today's good-morning chat now and opens it once it exists.
    func sendMorningCheckIn() async throws {
        if let chat = try await backend.sendMorningCheckIn() {
            openThreadRequest = chat
        }
    }
    func restartServer() async throws { try await backend.restartServer() }
    func shutdownServer() async throws { try await backend.shutdownServer() }

    /// True when this task is a temporary helper's (it has no elf of its own).
    func isHelperTask(_ task: AgentTask) -> Bool { conversation(task.threadID)?.hidden == true }
    func messageTrace(_ message: ChatMessage) async throws -> [ActivityEntry] {
        try await backend.messageTrace(message.id, in: message.threadID)
    }
    func forgetMemory(_ id: Int) async throws { try await backend.forgetMemory(id) }

    func activityLog(limit: Int = 200) async throws -> [ActivityEntry] {
        try await backend.activityLog(limit: limit)
    }

    private func upsert(_ chat: Conversation) {
        if let index = conversations.firstIndex(where: { $0.id == chat.id }) {
            conversations[index] = chat
        } else {
            conversations.append(chat)
        }
    }

    private func removeConversation(_ id: UUID) {
        messages.removeAll { $0.threadID == id }
        tasks.removeAll { $0.threadID == id }
        approvals.removeAll { $0.threadID == id }
        if let chat = conversation(id), chat.isMain {
            // Main chats come straight back, empty.
            conversations.removeAll { $0.id == id }
            conversations.append(Conversation(id: id, agentID: chat.agentID, title: chat.title,
                                              createdAt: .now, updatedAt: chat.updatedAt))
        } else {
            conversations.removeAll { $0.id == id }
        }
    }

    /// Every agent always has its main chat, even before the server mentions it.
    private func ensureMainChats() {
        for agent in agents where !conversations.contains(where: { $0.id == agent.id }) {
            conversations.append(.main(for: agent))
        }
    }

    func resetAgent(_ agentID: UUID) async throws {
        try await backend.resetAgent(agentID)
    }

    func deleteAgent(_ agentID: UUID) async throws {
        try await backend.deleteAgent(agentID)
    }

    func resetEverything() async throws {
        try await backend.resetEverything()
    }

    private func forgetHistory(of agentID: UUID) {
        let chats = Set(conversations.filter { $0.agentID == agentID }.map(\.id)).union([agentID])
        messages.removeAll { chats.contains($0.threadID) }
        tasks.removeAll { $0.agentID == agentID }
        approvals.removeAll { $0.agentID == agentID }
        conversations.removeAll { chats.contains($0.id) && $0.id != agentID }
    }

    // MARK: App lifecycle

    /// True while any agent is mid-task (not counting tasks waiting on your approval).
    var hasRunningWork: Bool {
        tasks.contains { $0.state == .running } || agents.contains { $0.status == .working }
    }

    /// Closing the app normally suspends it at once. While agents are working, ask iOS for
    /// extra time so they can finish and the "done" notification can go out. With the real
    /// homelab backend the work continues on the server and arrives as a push instead.
    func sceneDidEnterBackground() {
        guard hasRunningWork, backgroundWork == .invalid else { return }
        backgroundWork = UIApplication.shared.beginBackgroundTask(withName: "AgentWork") { [weak self] in
            MainActor.assumeIsolated { self?.endBackgroundWork() }
        }
    }

    /// Whether the app is open in front of you. The server holds pushes while it is, on any
    /// device, and the app only posts its own notifications when it isn't.
    private(set) var isAppActive = true

    func appActivityChanged(_ active: Bool) {
        isAppActive = active
        backend.setAppActive(active)
    }

    func sceneDidBecomeActive() {
        endBackgroundWork()
        Task { await uploadPhoneSnapshotIfDue() }
    }

    // MARK: Home screen widget

    /// Dobby's name, for the widget. Runs on every (re)connect.
    private func refreshWidget() {
        if let orchestrator { WidgetBridge.setOrchestratorName(orchestrator.persona.name) }
    }

    // MARK: Push

    func testPush() async throws -> [String] { try await backend.testPush() }
    func toolsets(of agentID: UUID) async throws -> [ToolsetChoice] { try await backend.toolsets(of: agentID) }

    func search(_ query: String) async throws -> [SearchResult] { try await backend.search(query) }
    func usage(days: Int) async throws -> UsageSummary { try await backend.usage(days: days) }

    // MARK: Projects

    /// Loaded when Projects or a chat list opens; they change only from this app or Dobby.
    private(set) var projects: [Project] = []

    func loadProjects() async throws { projects = try await backend.projects() }

    func saveProject(id: UUID?, name: String, brief: String) async throws -> Project {
        let project = try await backend.saveProject(id: id, name: name, brief: brief)
        replace(project)
        return project
    }

    func deleteProject(_ id: UUID) async throws {
        try await backend.deleteProject(id)
        projects.removeAll { $0.id == id }
        for index in conversations.indices where conversations[index].projectID == id {
            conversations[index].projectID = nil
        }
    }

    func addProjectFile(_ file: OutgoingFile, to projectID: UUID) async throws {
        replace(try await backend.addProjectFile(file, to: projectID))
    }

    func removeProjectFile(_ fileID: UUID, from projectID: UUID) async throws {
        replace(try await backend.removeProjectFile(fileID, from: projectID))
    }

    func moveChat(_ conversationID: UUID, toProject projectID: UUID?) async {
        do {
            upsert(try await backend.moveChat(conversationID, toProject: projectID))
        } catch {
            problem = "Couldn't move that chat. \(LiveBackend.describe(error))"
        }
    }

    private func replace(_ project: Project) {
        if let index = projects.firstIndex(where: { $0.id == project.id }) {
            projects[index] = project
        } else {
            projects.append(project)
        }
    }

    func fileChanges(in threadID: UUID) async throws -> [FileChangeSummary] {
        try await backend.fileChanges(in: threadID)
    }
    func fileChangeDiff(_ id: UUID) async throws -> String { try await backend.fileChangeDiff(id) }
    func undoFileChange(_ id: UUID) async throws -> FileChangeSummary { try await backend.undoFileChange(id) }

    // MARK: Plans

    /// Approve or reject a plan.
    func approvePlan(_ planID: UUID, approved: Bool) {
        let backend = self.backend
        Task {
            do {
                try await backend.approvePlan(planID, approved: approved)
            } catch {
                problem = "Couldn't answer the plan. \(LiveBackend.describe(error))"
            }
        }
    }

    /// Fetch plans for a thread from the server and merge them into the store.
    func loadPlans(for threadID: UUID) async {
        let backend = self.backend
        do {
            let fetched = try await backend.plans(threadID: threadID, status: nil)
            for plan in fetched {
                if let index = plans.firstIndex(where: { $0.id == plan.id }) {
                    plans[index] = plan
                } else {
                    plans.append(plan)
                }
            }
        } catch {
            // Not critical; plans will arrive via events anyway.
        }
    }

    // MARK: Scheduled tasks

    func schedules() async throws -> [ScheduledTask] { try await backend.schedules() }
    func addSchedule(_ fields: [String: Any]) async throws -> ScheduledTask { try await backend.addSchedule(fields) }
    func setSchedule(_ id: UUID, enabled: Bool) async throws -> ScheduledTask {
        try await backend.setSchedule(id, enabled: enabled)
    }
    func deleteSchedule(_ id: UUID) async throws { try await backend.deleteSchedule(id) }
    func runSchedule(_ id: UUID) async throws -> UUID? { try await backend.runSchedule(id) }
    func setToolsets(_ names: [String], of agentID: UUID) async throws -> [ToolsetChoice] {
        try await backend.setToolsets(names, of: agentID)
    }

    /// True once the server has the phone's push address.
    /// The server has this device's push address, so it does the notifying (and holds it
    /// while the app is open anywhere). Until then the app posts its own, while in the background.
    private(set) var pushIsOn = false

    func registerPushToken(_ token: String) async -> Bool {
        guard !isDemoMode else { return false }
        do {
            try await backend.registerPushToken(token)
            pushIsOn = true
            return true
        } catch {
            return false  // Tried again on the next launch.
        }
    }

    // MARK: Links

    /// houseelves://ask, from the Ask Dobby widget: Dobby's latest chat, ready to type.
    func handleOpen(_ url: URL) {
        guard url.scheme == "houseelves", url.host == "ask" else { return }
        pendingAsk = true
        openPendingAsk()
    }

    private func openPendingAsk() {
        guard pendingAsk, let dobby = orchestrator else { return }  // Not loaded yet: the snapshot calls again.
        pendingAsk = false
        openThreadRequest = conversations(for: dobby.id).first?.id ?? dobby.id
        focusComposerRequest = true
    }

    // MARK: iPhone data

    private func answerPhone(id: String, kind: String, argumentsJSON: String) {
        let arguments = (try? JSONSerialization.jsonObject(with: Data(argumentsJSON.utf8))) as? [String: Any] ?? [:]
        let backend = self.backend
        Task {
            do {
                let result = try await PhoneData.shared.answer(kind: kind, arguments: arguments)
                try await backend.answerPhoneRequest(id, result: result, error: nil)
            } catch let refusal as PhoneData.Refusal {
                try? await backend.answerPhoneRequest(id, result: nil, error: refusal.errorDescription)
            } catch {
                // Another of your devices may have answered first; that's fine.
                try? await backend.answerPhoneRequest(id, result: nil, error: error.localizedDescription)
            }
        }
    }

    /// Upcoming events, reminders and Health numbers, for when the phone isn't connected. At most every 10 minutes.
    func uploadPhoneSnapshotIfDue() async {
        guard !isDemoMode, lastPhoneSnapshot.map({ $0.timeIntervalSinceNow < -600 }) ?? true else { return }
        lastPhoneSnapshot = .now
        var data = await PhoneData.shared.snapshot()
        // Where the phone is, for the morning check-in's local news even before you've sent a message.
        if let place = LocationProvider.shared.summary { data["location"] = place }
        await uploadPhoneSnapshot(data)
    }

    func uploadPhoneSnapshot(_ data: [String: Any]) async {
        guard !isDemoMode, !data.isEmpty else { return }
        try? await backend.uploadPhoneSnapshot(data)
    }

    private func endBackgroundWork() {
        guard backgroundWork != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundWork)
        backgroundWork = .invalid
    }

    // MARK: Events

    private func apply(_ event: BackendEvent) {
        switch event {
        case let .snapshot(snapshot):
            // The server's picture wins: this is what restores a new phone or a reinstall.
            agents = snapshot.agents
            tasks = snapshot.tasks
            approvals = snapshot.approvals
            messages = snapshot.messages
            conversations = snapshot.conversations
            plans = []  // Plans come separately via events
            drafts = [:]
            unconfirmed = [:]
            ensureMainChats()
            openPendingAsk()
            refreshWidget()
            Task { await uploadPhoneSnapshotIfDue() }
        case let .connection(state):
            connection = state
        case let .agentReset(id):
            forgetHistory(of: id)
        case let .agentRemoved(id):
            forgetHistory(of: id)
            conversations.removeAll { $0.agentID == id }
            agents.removeAll { $0.id == id }
        case let .agentUpdated(agent):
            if let index = agents.firstIndex(where: { $0.id == agent.id }) {
                agents[index] = agent
            }
            if agent.role.isOrchestrator { WidgetBridge.setOrchestratorName(agent.persona.name) }
        case let .agentStatus(id, status, line):
            guard let index = agents.firstIndex(where: { $0.id == id }) else { return }
            agents[index].status = status
            agents[index].statusLine = line
            let current = tasks.first { $0.agentID == id && ($0.state == .running || $0.state == .waitingApproval) }
            LiveActivityManager.shared.refresh(agent: agents[index], task: current)
            if !hasRunningWork { endBackgroundWork() }
        case let .agentCreated(agent):
            if !agents.contains(where: { $0.id == agent.id }) {
                agents.append(agent)
            }
            ensureMainChats()
        case let .conversation(chat):
            upsert(chat)
        case let .conversationRemoved(id):
            removeConversation(id)
        case let .messagesRemoved(threadID, ids):
            let gone = Set(ids)
            messages.removeAll { $0.threadID == threadID && gone.contains($0.id) }
        case let .phoneRequest(id, kind, argumentsJSON):
            answerPhone(id: id, kind: kind, argumentsJSON: argumentsJSON)
        case let .draft(threadID, agentID, text):
            if text.isEmpty {
                drafts[threadID] = nil
            } else if let agentID {
                // Same id for the whole reply, so the bubble grows instead of being replaced.
                let id = drafts[threadID]?.id ?? UUID()
                drafts[threadID] = ChatMessage(id: id, threadID: threadID, sender: .agent(agentID), text: text,
                                               date: .now)
            }
        case let .message(message):
            guard !messages.contains(where: { $0.id == message.id }) else { return }
            if message.sender == .user,
               let local = unconfirmed.first(where: { $0.value.threadID == message.threadID
                                                        && $0.value.text == message.text })?.key,
               let index = messages.firstIndex(where: { $0.id == local }) {
                // The server's copy of a message already on screen: swap it in where it is.
                unconfirmed[local] = nil
                streamedMessageIDs.insert(message.id)
                messages[index] = message
                return
            }
            if let draft = drafts[message.threadID], draft.sender == message.sender {
                drafts[message.threadID] = nil
                streamedMessageIDs.insert(message.id)
            }
            messages.append(message)
            if let index = conversations.firstIndex(where: { $0.id == message.threadID }) {
                conversations[index].updatedAt = message.date
            }
            if case let .agent(id) = message.sender, let sender = agent(id) {
                let finished = tasks.first { $0.agentID == id && $0.threadID == message.threadID && $0.state == .done }
                NotificationManager.shared.notifyResult(from: sender.persona.name, finishedTask: finished?.title,
                                                        text: message.text, threadID: message.threadID)
            }
        case let .task(task):
            if let index = tasks.firstIndex(where: { $0.id == task.id }) {
                tasks[index] = task
            } else {
                tasks.insert(task, at: 0)
            }
            LiveActivityManager.shared.update(task: task, agent: agent(task.agentID))
        case let .approvalRequested(approval):
            guard !approvals.contains(where: { $0.id == approval.id }) else { return }
            approvals.append(approval)
            NotificationManager.shared.notify(approval, from: agent(approval.agentID)?.persona.name ?? "An agent")
        case let .approvalResolved(id):
            approvals.removeAll { $0.id == id }
            NotificationManager.shared.clear(approvalID: id)
        case let .plan(plan):
            if let index = plans.firstIndex(where: { $0.id == plan.id }) {
                plans[index] = plan
            } else {
                plans.append(plan)
            }
        case let .planRemoved(id):
            plans.removeAll { $0.id == id }
        case let .planStatusPill(planID, agentID, text):
            // Status pills are transient; could be shown in a banner or toast
            break
        }
    }
}
