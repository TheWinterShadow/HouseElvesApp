import Foundation

/// Offline stand-in for the agent server.
/// Starts with only the orchestrator. When a request needs a skill nobody has,
/// the orchestrator proposes a new specialist and creates it once you approve.
final class MockBackend: BackendClient {
    private enum Parked {
        case action(task: AgentTask, agentID: UUID, threadID: UUID, origin: UUID?, doneReply: String)
        case newAgent(agent: Agent, request: String, threadID: UUID)
    }

    private var agents: [Agent]
    private var continuation: AsyncStream<BackendEvent>.Continuation?
    private var parked: [UUID: Parked] = [:]
    /// Extra chats you opened: chat id -> the agent it's with. Main chats use the agent's id.
    private var chatOwners: [UUID: UUID] = [:]
    /// Bumped by Stop. Work notes the count when it starts and gives up when it has changed.
    private var stops: [UUID: Int] = [:]

    init() {
        agents = [
            Agent(id: UUID(), role: .orchestrator,
                  persona: Persona(name: "Dobby", avatarSymbol: AgentRole.orchestrator.defaultSymbol,
                                   tone: "Eager and loyal")),
        ]
    }

    // MARK: BackendClient

    var echoesUserMessages: Bool { false }

    func events() -> AsyncStream<BackendEvent> {
        let (stream, continuation) = AsyncStream.makeStream(of: BackendEvent.self)
        self.continuation = continuation
        continuation.yield(.snapshot(Snapshot(agents: agents, tasks: [], approvals: [], messages: [])))
        continuation.yield(.connection(.demo))
        Task { await self.greet() }
        return stream
    }

    func send(_ text: String, in threadID: UUID) async {
        let started = stops[threadID, default: 0]
        let ownerID = chatOwners[threadID] ?? threadID
        // Talking straight to a specialist skips routing.
        if let direct = agents.first(where: { $0.id == ownerID && !$0.role.isOrchestrator }) {
            await run(text, by: direct, in: threadID)
            return
        }

        setStatus(orchestrator, .working, "thinking")
        await pause(0.8)
        guard stops[threadID, default: 0] == started else { return }

        guard let skill = SkillCatalog.match(text) else {
            setStatus(orchestrator, .idle, nil)
            await run(text, by: orchestrator, in: threadID)
            return
        }

        if let existing = agents.first(where: { $0.role.id == skill.role.id }) {
            await handOff(text, to: existing, from: threadID)
            return
        }

        await proposeAgent(for: skill, request: text, in: threadID)
    }

    func setTrust(_ trusted: Bool, for conversation: Conversation) async throws -> Conversation {
        var chat = conversation
        chat.trusted = trusted
        emit(.conversation(chat))
        return chat
    }

    func resolve(approvalID: UUID, approved: Bool, trustChat: Bool) async {
        guard let item = parked.removeValue(forKey: approvalID) else { return }
        emit(.approvalResolved(approvalID))

        switch item {
        case let .newAgent(agent, request, threadID):
            if approved {
                agents.append(agent)
                emit(.agentCreated(agent))
                say("Meet \(agent.persona.name), your new \(agent.role.title.lowercased()) agent. "
                    + "You can rename them or give them a photo in Agents. Handing your request over now.",
                    in: threadID)
                await pause(0.6)
                await handOff(request, to: agent, from: threadID)
            } else {
                setStatus(orchestrator, .idle, nil)
                say("No problem, I won't create one. I can't do that well on my own yet, "
                    + "so ask again whenever you want the help.", in: threadID)
            }

        case let .action(task, agentID, threadID, origin, doneReply):
            guard let worker = agents.first(where: { $0.id == agentID }) else { return }
            var task = task
            task.log.append(LogEntry(date: .now, kind: .approval, text: approved ? "Approved" : "Denied"))
            if approved {
                task.state = .running
                emit(.task(task))
                setStatus(worker, .working, "carrying it out")
                await pause(1.2)
                await finish(task, by: worker, in: threadID, reply: doneReply, origin: origin)
            } else {
                task.state = .cancelled
                emit(.task(task))
                emit(.message(ChatMessage(id: UUID(), threadID: threadID, sender: .agent(worker.id),
                                          text: "Understood, I left it alone.", date: .now)))
                setStatus(worker, .idle, nil)
                if let origin {
                    setStatus(orchestrator, .idle, nil)
                    say("\(worker.persona.name) left it alone, as you asked.", in: origin)
                }
            }
        }
    }

    func updatePersona(_ persona: Persona, for agentID: UUID) async {
        guard let index = agents.firstIndex(where: { $0.id == agentID }) else { return }
        agents[index].persona = persona
    }

    func send(_ text: String, in threadID: UUID, attachments: [OutgoingFile]) async throws {
        // Demo mode has no server to keep files on; the request still goes through.
        let names = attachments.map(\.name).joined(separator: ", ")
        await send(names.isEmpty ? text : "\(text) [attached: \(names)]", in: threadID)
    }

    func fileData(_ attachment: Attachment) async throws -> Data {
        throw URLError(.fileDoesNotExist)
    }

    func voiceCapabilities() async -> VoiceCapabilities { VoiceCapabilities() }

    func transcribe(_ audio: Data, mimeType: String) async throws -> String {
        throw URLError(.unsupportedURL)
    }

    func speech(for text: String) async throws -> Data {
        throw URLError(.unsupportedURL)
    }

    func newConversation(with agentID: UUID) async throws -> Conversation {
        let chat = Conversation(id: UUID(), agentID: agentID, title: "New chat", createdAt: .now, updatedAt: .now)
        chatOwners[chat.id] = agentID
        emit(.conversation(chat))
        return chat
    }

    /// Stop: anything working for this chat gives up at its next step, waiting approvals go,
    /// the elves go idle, and the chat says "Stopped." like the real server.
    func stop(in conversationID: UUID) async throws {
        stops[conversationID, default: 0] += 1
        for (id, item) in parked {
            let thread: UUID = switch item {
            case let .action(_, _, threadID, origin, _): origin ?? threadID
            case let .newAgent(_, _, threadID): threadID
            }
            guard thread == conversationID else { continue }
            parked[id] = nil
            emit(.approvalResolved(id))
        }
        for agent in agents where agent.status == .working || agent.status == .needsApproval {
            setStatus(agent, .idle, nil)
        }
        let owner = chatOwners[conversationID] ?? conversationID
        emit(.message(ChatMessage(id: UUID(), threadID: conversationID, sender: .agent(owner),
                                  text: "Stopped.", date: .now)))
    }

    func usage(days: Int) async throws -> UsageSummary { throw URLError(.unsupportedURL) }

    func projects() async throws -> [Project] { [] }
    func saveProject(id: UUID?, name: String, brief: String) async throws -> Project { throw URLError(.unsupportedURL) }
    func deleteProject(_ id: UUID) async throws {}
    func addProjectFile(_ file: OutgoingFile, to projectID: UUID) async throws -> Project {
        throw URLError(.unsupportedURL)
    }
    func removeProjectFile(_ fileID: UUID, from projectID: UUID) async throws -> Project {
        throw URLError(.unsupportedURL)
    }
    func moveChat(_ conversationID: UUID, toProject projectID: UUID?) async throws -> Conversation {
        throw URLError(.unsupportedURL)
    }
    func newConversation(with agentID: UUID, projectID: UUID?) async throws -> Conversation {
        try await newConversation(with: agentID)
    }

    func fileChanges(in threadID: UUID) async throws -> [FileChangeSummary] { [] }
    func fileChangeDiff(_ id: UUID) async throws -> String { "" }
    func undoFileChange(_ id: UUID) async throws -> FileChangeSummary { throw URLError(.unsupportedURL) }

    func search(_ query: String) async throws -> [SearchResult] { [] }

    func schedules() async throws -> [ScheduledTask] { [] }
    func addSchedule(_ fields: [String: Any]) async throws -> ScheduledTask {
        throw URLError(.unsupportedURL)
    }
    func setSchedule(_ id: UUID, enabled: Bool) async throws -> ScheduledTask {
        throw URLError(.unsupportedURL)
    }
    func deleteSchedule(_ id: UUID) async throws {}
    func runSchedule(_ id: UUID) async throws -> UUID? { nil }

    func resend(in threadID: UUID, messageID: UUID?, text: String?) async throws {}

    func deleteConversation(_ conversationID: UUID) async throws {
        chatOwners[conversationID] = nil
        emit(.conversationRemoved(conversationID))
    }

    private var demoMemory = [
        MemoryEntry(id: 2, text: "Always ask before pushing to main.", savedAt: .now.addingTimeInterval(-3600)),
        MemoryEntry(id: 1, text: "The person prefers Fahrenheit and miles.", savedAt: .now.addingTimeInterval(-86400)),
    ]

    func memoryEntries(of agentID: UUID?) async throws -> [MemoryEntry] { agentID == nil ? demoMemory : [] }

    func sendMorningCheckIn() async throws -> UUID? { nil }
    func shutdownServer() async throws {}
    func registerPushToken(_ token: String) async throws {}
    func testPush() async throws -> [String] { ["Demo mode: no server to send from."] }
    func toolsets(of agentID: UUID) async throws -> [ToolsetChoice] { [] }
    func setToolsets(_ names: [String], of agentID: UUID) async throws -> [ToolsetChoice] { [] }
    func answerPhoneRequest(_ id: String, result: Any?, error: String?) async throws {}
    func uploadPhoneSnapshot(_ data: [String: Any]) async throws {}

    func restartServer() async throws {}

    func messageTrace(_ messageID: UUID, in threadID: UUID) async throws -> [ActivityEntry] { [] }

    func forgetMemory(_ id: Int) async throws {
        demoMemory.removeAll { $0.id == id }
    }

    func activityLog(limit: Int) async throws -> [ActivityEntry] {
        [ActivityEntry(json: ["kind": "message_out", "agent": "Dobby",
                              "text": "Demo mode keeps no log. Connect your server to see every action."])]
    }

    func resetAgent(_ agentID: UUID) async {
        emit(.agentReset(agentID))
    }

    func deleteAgent(_ agentID: UUID) async {
        guard agentID != orchestrator.id else { return }
        agents.removeAll { $0.id == agentID }
        emit(.agentRemoved(agentID))
    }

    func resetEverything() async {
        parked.removeAll()
        agents = [agents[0]]
        agents[0].status = .idle
        agents[0].statusLine = nil
        emit(.snapshot(Snapshot(agents: agents, tasks: [], approvals: [], messages: [])))
        await greet()
    }

    // MARK: Plans

    func plans(threadID: UUID?, status: PlanStatus?) async throws -> [Plan] { [] }

    func plan(_ planID: UUID) async throws -> Plan {
        throw URLError(.fileDoesNotExist)
    }

    func createPlan(title: String, description: String, steps: [PlanStep], in threadID: UUID) async throws -> Plan {
        throw URLError(.unsupportedURL)
    }

    func approvePlan(_ planID: UUID, approved: Bool) async throws {
        throw URLError(.unsupportedURL)
    }

    func executePlan(_ planID: UUID) async throws {
        throw URLError(.unsupportedURL)
    }

    func cancelPlan(_ planID: UUID) async throws {
        throw URLError(.unsupportedURL)
    }

    func deletePlan(_ planID: UUID) async throws {
        throw URLError(.unsupportedURL)
    }

    // MARK: Simulation

    private var orchestrator: Agent { agents[0] }

    private func greet() async {
        await pause(1)
        say("Hi, I'm Dobby. I'll bring in helper elves as you need them. "
            + "Ask me about your calendar, code, research, email, travel or your home.",
            in: orchestrator.id)
    }

    private func proposeAgent(for skill: SkillCatalog.Skill, request: String, in threadID: UUID) async {
        // One open proposal per skill.
        let alreadyProposed = parked.values.contains {
            if case let .newAgent(agent, _, _) = $0 { return agent.role.id == skill.role.id }
            return false
        }
        guard !alreadyProposed else {
            setStatus(orchestrator, .needsApproval, "waiting for your approval")
            say("I'm still waiting on your OK to create a \(skill.role.title.lowercased()) agent.", in: threadID)
            return
        }

        let name = nextName(preferring: skill.suggestedName)
        let agent = Agent(id: UUID(), role: skill.role,
                          persona: Persona(name: name, avatarSymbol: skill.role.defaultSymbol, tone: skill.tone))

        setStatus(orchestrator, .working, "planning a new agent")
        await pause(0.8)
        say("Nobody on the team handles \(skill.role.title.lowercased()) yet. "
            + "I'd like to create \(name) for it. Approve and I'll set them up.", in: threadID)

        let approval = Approval(id: UUID(), kind: .newAgent(agent), agentID: orchestrator.id, taskID: nil,
                                threadID: threadID, action: "Create a new agent",
                                detail: "\(name), \(skill.role.title). Tools: \(skill.role.toolSummary)",
                                tier: .risky)
        parked[approval.id] = .newAgent(agent: agent, request: request, threadID: threadID)
        setStatus(orchestrator, .needsApproval, "waiting for your approval")
        emit(.approvalRequested(approval))
    }

    /// Dobby asks a teammate: the request and the work happen in the teammate's chat,
    /// and Dobby brings the answer back to yours.
    private func handOff(_ text: String, to worker: Agent, from origin: UUID) async {
        setStatus(orchestrator, .working, "waiting on \(worker.persona.name)")
        say(text, in: worker.id)
        await pause(0.4)
        await run(text, by: worker, in: worker.id, origin: origin)
    }

    private func run(_ text: String, by worker: Agent, in threadID: UUID, origin: UUID? = nil) async {
        var task = AgentTask(id: UUID(), agentID: worker.id, threadID: threadID,
                             title: String(text.prefix(48)), state: .running,
                             startedAt: .now, log: [], originThreadID: origin)
        emit(.task(task))
        let watched = origin ?? threadID
        let started = stops[watched, default: 0]

        for step in steps(for: worker) {
            setStatus(worker, .working, step.status)
            task.log.append(LogEntry(date: .now, kind: step.kind, text: step.log))
            emit(.task(task))
            await pause(1.1)
            guard stops[watched, default: 0] == started else {
                task.state = .cancelled
                task.log.append(LogEntry(date: .now, kind: .result, text: "Stopped"))
                emit(.task(task))
                return
            }
        }

        if let risky = SkillCatalog.riskyAction(for: text, roleID: worker.role.id) {
            // The card shows up where you asked: Dobby's chat when he handed this off.
            let approval = Approval(id: UUID(), kind: .action, agentID: worker.id, taskID: task.id,
                                    threadID: origin ?? threadID, action: risky.action, detail: risky.detail,
                                    tier: risky.tier)
            task.state = .waitingApproval
            task.log.append(LogEntry(date: .now, kind: .approval, text: "Paused: \(risky.action) needs approval"))
            emit(.task(task))
            setStatus(worker, .needsApproval, "waiting for your approval")
            parked[approval.id] = .action(task: task, agentID: worker.id, threadID: threadID, origin: origin,
                                          doneReply: risky.doneReply)
            emit(.approvalRequested(approval))
            return
        }

        await finish(task, by: worker, in: threadID, reply: reply(for: worker), origin: origin)
    }

    private func finish(_ task: AgentTask, by worker: Agent, in threadID: UUID, reply: String,
                        origin: UUID? = nil) async {
        var task = task
        task.state = .done
        task.log.append(LogEntry(date: .now, kind: .result, text: reply))
        emit(.task(task))
        emit(.message(ChatMessage(id: UUID(), threadID: threadID, sender: .agent(worker.id),
                                  text: reply, date: .now)))
        setStatus(worker, .hasResult, nil)
        if let origin {
            let started = stops[origin, default: 0]
            setStatus(orchestrator, .working, "reading \(worker.persona.name)'s report")
            await pause(0.8)
            guard stops[origin, default: 0] == started else { return }
            say("\(worker.persona.name) looked into it. \(reply)", in: origin)
            setStatus(orchestrator, .hasResult, nil)
        }
        await pause(4)
        if orchestrator.status == .hasResult {
            setStatus(orchestrator, .idle, nil)
        }
        if agents.first(where: { $0.id == worker.id })?.status == .hasResult {
            setStatus(worker, .idle, nil)
        }
    }

    private func steps(for agent: Agent) -> [SkillCatalog.Step] {
        SkillCatalog.skill(id: agent.role.id)?.steps
            ?? [SkillCatalog.Step(status: "thinking", kind: .thought, log: "No specialist needed; answering directly.")]
    }

    private func reply(for agent: Agent) -> String {
        SkillCatalog.skill(id: agent.role.id)?.reply
            ?? "Mock reply from the orchestrator. Once the backend is live, the model's answer lands here."
    }

    private func nextName(preferring preferred: String) -> String {
        let taken = Set(agents.map(\.persona.name))
        if !taken.contains(preferred) { return preferred }
        return SkillCatalog.spareNames.first { !taken.contains($0) } ?? "Elf \(agents.count)"
    }

    private func say(_ text: String, in threadID: UUID) {
        emit(.message(ChatMessage(id: UUID(), threadID: threadID, sender: .agent(orchestrator.id),
                                  text: text, date: .now)))
    }

    private func setStatus(_ agent: Agent, _ status: AgentStatus, _ line: String?) {
        if let index = agents.firstIndex(where: { $0.id == agent.id }) {
            agents[index].status = status
            agents[index].statusLine = line
        }
        emit(.agentStatus(agentID: agent.id, status: status, line: line))
    }

    private func emit(_ event: BackendEvent) {
        continuation?.yield(event)
    }

    private func pause(_ seconds: Double) async {
        try? await Task.sleep(for: .seconds(seconds))
    }
}

/// The skills the mock orchestrator knows how to spin up. On the real server this
/// comes from installed skills and MCP servers, so the list can grow without an app update.
enum SkillCatalog {
    struct Step {
        let status: String
        let kind: LogEntry.Kind
        let log: String
    }

    struct Skill {
        let role: AgentRole
        let suggestedName: String
        let tone: String
        let keywords: [String]
        let steps: [Step]
        let reply: String
    }

    struct Risky {
        let action: String
        let detail: String
        let tier: RiskTier
        /// What the agent says once the action is approved and done.
        let doneReply: String
    }

    static let spareNames = ["Nettle", "Tansy", "Moss", "Fennel", "Quill", "Sorrel", "Bracken", "Juniper"]

    static func skill(id: String) -> Skill? { skills.first { $0.role.id == id } }

    static func match(_ text: String) -> Skill? {
        let lowered = text.lowercased()
        return skills.first { skill in skill.keywords.contains { lowered.contains($0) } }
    }

    static func riskyAction(for text: String, roleID: String) -> Risky? {
        let lowered = text.lowercased()
        switch roleID {
        case "calendar" where lowered.contains("delete") || lowered.contains("cancel"):
            return Risky(action: "Delete a calendar event", detail: "Remove \"Team sync\" on Friday at 10:00", tier: .risky,
                         doneReply: "Done. Friday's team sync is cancelled and attendees were notified.")
        case "development" where lowered.contains("push") || lowered.contains("deploy"):
            return Risky(action: "Push to main", detail: "Push branch feature/home-screen to origin/main", tier: .dangerous,
                         doneReply: "Pushed feature/home-screen to main. CI is running.")
        case "email" where lowered.contains("send") || lowered.contains("reply"):
            return Risky(action: "Send an email", detail: "Send the drafted reply on your behalf", tier: .risky,
                         doneReply: "Sent. I'll flag it if they reply.")
        case "home" where lowered.contains("unlock"):
            return Risky(action: "Unlock the front door", detail: "Unlock the front door smart lock", tier: .dangerous,
                         doneReply: "The front door is unlocked. It will relock in 5 minutes.")
        default:
            return nil
        }
    }

    static let skills: [Skill] = [
        Skill(role: AgentRole(id: "calendar", title: "Calendar", toolSummary: "Calendar MCP",
                              defaultSymbol: "calendar", paletteIndex: 1,
                              sampleRequests: ["What's on my calendar tomorrow?", "Cancel Friday's team sync"]),
              suggestedName: "Winky", tone: "Precise",
              keywords: ["calendar", "meeting", "schedule", "event", "sync"],
              steps: [Step(status: "reading your calendar", kind: .toolCall, log: "calendar.list_events(range: \"this week\")"),
                      Step(status: "checking for conflicts", kind: .thought, log: "Comparing the request against existing events.")],
              reply: "You have three meetings tomorrow. The first starts at 9:30."),
        Skill(role: AgentRole(id: "development", title: "Development", toolSummary: "Git, shell, test runner",
                              defaultSymbol: "hammer.fill", paletteIndex: 2,
                              sampleRequests: ["Run the tests", "Push the home screen branch"]),
              suggestedName: "Kreacher", tone: "Grumpy but thorough",
              keywords: ["code", "bug", "build", "push", "deploy", "test", "branch", "repo"],
              steps: [Step(status: "reading the repo", kind: .toolCall, log: "git.status()"),
                      Step(status: "running the test suite", kind: .toolCall, log: "shell.run(\"pytest -q\")"),
                      Step(status: "summarizing results", kind: .thought, log: "Grouping failures by module.")],
              reply: "Tests pass on the branch. Two flaky ones are worth a look."),
        Skill(role: AgentRole(id: "architecture", title: "System architecture", toolSummary: "Docs and diagrams",
                              defaultSymbol: "building.columns.fill", paletteIndex: 3,
                              sampleRequests: ["Review the backend design"]),
              suggestedName: "Hokey", tone: "Calm and methodical",
              keywords: ["architecture", "design", "system", "diagram", "infra"],
              steps: [Step(status: "reviewing the current design", kind: .toolCall, log: "obsidian.search(\"architecture\")"),
                      Step(status: "weighing options", kind: .thought, log: "Comparing two layouts against the latency budget.")],
              reply: "The design holds up. The main risk is the push sender being a single point of failure."),
        Skill(role: AgentRole(id: "research", title: "Research", toolSummary: "Obsidian vault, web search",
                              defaultSymbol: "book.fill", paletteIndex: 4,
                              sampleRequests: ["Research local models for tool calling"]),
              suggestedName: "Tilly", tone: "Curious",
              keywords: ["research", "look up", "compare", "find", "notes"],
              steps: [Step(status: "searching your notes", kind: .toolCall, log: "obsidian.search(query)"),
                      Step(status: "reading sources", kind: .thought, log: "Pulling the most relevant notes.")],
              reply: "I found three relevant notes and summarized them in your vault."),
        Skill(role: AgentRole(id: "email", title: "Email", toolSummary: "Mail MCP",
                              defaultSymbol: "envelope.fill", paletteIndex: 5,
                              sampleRequests: ["Summarize my inbox", "Reply to the landlord"]),
              suggestedName: "Pip", tone: "Polite and brief",
              keywords: ["email", "inbox", "reply", "mail"],
              steps: [Step(status: "reading your inbox", kind: .toolCall, log: "mail.list(unread: true)"),
                      Step(status: "drafting", kind: .thought, log: "Drafting a short reply.")],
              reply: "You have 12 unread emails. Two need a reply today."),
        Skill(role: AgentRole(id: "travel", title: "Travel", toolSummary: "Flights and hotel search",
                              defaultSymbol: "airplane", paletteIndex: 6,
                              sampleRequests: ["Find flights to Denver next month"]),
              suggestedName: "Wren", tone: "Upbeat",
              keywords: ["flight", "trip", "travel", "hotel"],
              steps: [Step(status: "searching flights", kind: .toolCall, log: "travel.search_flights(dest: \"DEN\")"),
                      Step(status: "comparing prices", kind: .thought, log: "Ranking by price and total travel time.")],
              reply: "The best nonstop is $214 round trip, leaving Friday morning."),
        Skill(role: AgentRole(id: "home", title: "Home automation", toolSummary: "Home Assistant MCP",
                              defaultSymbol: "house.fill", paletteIndex: 7,
                              sampleRequests: ["Turn off the living room lights", "Unlock the front door"]),
              suggestedName: "Bramble", tone: "Cozy",
              keywords: ["lights", "thermostat", "lock", "unlock", "home assistant"],
              steps: [Step(status: "checking your devices", kind: .toolCall, log: "home.list_devices()")],
              reply: "Done. The living room lights are off."),
    ]
}
