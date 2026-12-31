import Foundation

/// Everything the UI needs from the agent server. `LiveBackend` talks to your homelab;
/// `MockBackend` fakes it for demo mode. Views never know which one is plugged in.
protocol BackendClient: AnyObject {
    /// True when the server sends your own messages back as events, so the app
    /// shouldn't add them locally too.
    var echoesUserMessages: Bool { get }

    /// A snapshot first, then live events, until the stream is cancelled.
    func events() -> AsyncStream<BackendEvent>
    func send(_ text: String, in threadID: UUID) async throws
    /// A message with files or pictures attached.
    func send(_ text: String, in threadID: UUID, attachments: [OutgoingFile]) async throws
    /// The bytes of a file shared in a chat.
    func fileData(_ attachment: Attachment) async throws -> Data

    /// What the server can do for voice mode. Anything it can't, the phone does itself.
    func voiceCapabilities() async -> VoiceCapabilities
    /// Text from a recording, using the server's Whisper.
    func transcribe(_ audio: Data, mimeType: String) async throws -> String
    /// A spoken reply (WAV) from the server's voice.
    func speech(for text: String) async throws -> Data
    /// trustChat: approve this, and let later risky actions in its chat go ahead without asking.
    func resolve(approvalID: UUID, approved: Bool, trustChat: Bool) async throws
    /// Trust a chat (risky actions in it stop asking; Face ID ones still ask) or stop trusting it.
    func setTrust(_ trusted: Bool, for conversation: Conversation) async throws -> Conversation
    /// Whether the app is open in front of you, so the server holds pushes while it is (on any device).
    func setAppActive(_ active: Bool)
    /// Stop everything working for a chat: the reply being written, its teammates' work, its approvals.
    func stop(in conversationID: UUID) async throws
    /// Model calls over the last days, per day and per elf.
    func usage(days: Int) async throws -> UsageSummary
    /// Projects: a brief and files every chat in the project starts with.
    func projects() async throws -> [Project]
    /// Creates one when id is nil.
    func saveProject(id: UUID?, name: String, brief: String) async throws -> Project
    func deleteProject(_ id: UUID) async throws
    func addProjectFile(_ file: OutgoingFile, to projectID: UUID) async throws -> Project
    func removeProjectFile(_ fileID: UUID, from projectID: UUID) async throws -> Project
    /// Move a chat into a project, or out of one (nil).
    func moveChat(_ conversationID: UUID, toProject projectID: UUID?) async throws -> Conversation
    func newConversation(with agentID: UUID, projectID: UUID?) async throws -> Conversation
    /// Files the elves changed while working for a chat, newest first; one change's diff; undo it.
    func fileChanges(in threadID: UUID) async throws -> [FileChangeSummary]
    func fileChangeDiff(_ id: UUID) async throws -> String
    func undoFileChange(_ id: UUID) async throws -> FileChangeSummary
    /// Messages in any chat containing every word, newest first.
    func search(_ query: String) async throws -> [SearchResult]
    /// Scheduled tasks: list, add (the server's JSON fields), switch on or off, delete, run now.
    func schedules() async throws -> [ScheduledTask]
    func addSchedule(_ fields: [String: Any]) async throws -> ScheduledTask
    func setSchedule(_ id: UUID, enabled: Bool) async throws -> ScheduledTask
    func deleteSchedule(_ id: UUID) async throws
    /// Runs it now; returns the chat it answers in.
    func runSchedule(_ id: UUID) async throws -> UUID?
    /// Take back one of your messages and everything after it, and send it again: with new text
    /// (edit), or as it was (retry; your latest message when messageID is nil).
    func resend(in threadID: UUID, messageID: UUID?, text: String?) async throws
    func updatePersona(_ persona: Persona, for agentID: UUID) async throws

    /// Open a fresh chat with an agent. The other chats stay as they are.
    func newConversation(with agentID: UUID) async throws -> Conversation
    /// Delete a chat and its messages. Deleting an agent's main chat empties it instead.
    func deleteConversation(_ conversationID: UUID) async throws
    /// How a message came about: the model calls, tool calls, hand-offs and approvals behind it,
    /// read back from the server's action log. Oldest first.
    func messageTrace(_ messageID: UUID, in threadID: UUID) async throws -> [ActivityEntry]
    /// Restart the server (it refuses if its code no longer loads). The app reconnects by itself.
    func restartServer() async throws
    /// Long-term memory, newest first: the team's shared memory (nil), or one elf's own.
    func memoryEntries(of agentID: UUID?) async throws -> [MemoryEntry]
    /// Start today's good-morning chat with the orchestrator now. Returns the new chat.
    func sendMorningCheckIn() async throws -> UUID?
    /// Every toolset and whether this elf has it.
    func toolsets(of agentID: UUID) async throws -> [ToolsetChoice]
    /// Give this elf exactly these toolsets (beyond what mcp.json gives its role).
    func setToolsets(_ names: [String], of agentID: UUID) async throws -> [ToolsetChoice]
    /// Ask the server to push a test notification to every signed-up phone; how each went.
    func testPush() async throws -> [String]
    /// Give the server this phone's push address, so it can notify you while the app is closed.
    func registerPushToken(_ token: String) async throws
    /// Stop the server for good (it stays off until started at the Mac).
    func shutdownServer() async throws
    /// The iPhone's answer to a question the server asked it (calendar, contacts, Health).
    func answerPhoneRequest(_ id: String, result: Any?, error: String?) async throws
    /// What the server keeps for when the phone isn't connected.
    func uploadPhoneSnapshot(_ data: [String: Any]) async throws
    /// Removes one entry from long-term memory.
    func forgetMemory(_ id: Int) async throws
    /// The server's action log, newest first: messages, model calls, tool calls, approvals.
    func activityLog(limit: Int) async throws -> [ActivityEntry]

    /// Clear an agent's chat, tasks and notes. The agent stays.
    func resetAgent(_ agentID: UUID) async throws
    /// Remove a specialist entirely. The orchestrator can't be deleted.
    func deleteAgent(_ agentID: UUID) async throws
    /// Start over with a fresh orchestrator and nothing else.
    func resetEverything() async throws

    // MARK: - Plans
    /// List plans, optionally filtered by thread and/or status.
    func plans(threadID: UUID?, status: PlanStatus?) async throws -> [Plan]
    /// Get a specific plan by id.
    func plan(_ planID: UUID) async throws -> Plan
    /// Create a new plan in a thread.
    func createPlan(title: String, description: String, steps: [PlanStep], in threadID: UUID) async throws -> Plan
    /// Approve or reject a plan.
    func approvePlan(_ planID: UUID, approved: Bool) async throws
    /// Start executing an approved plan.
    func executePlan(_ planID: UUID) async throws
    /// Cancel a plan that's currently executing.
    func cancelPlan(_ planID: UUID) async throws
    /// Delete a plan.
    func deletePlan(_ planID: UUID) async throws
}

extension BackendClient {
    func setAppActive(_ active: Bool) {}
}
