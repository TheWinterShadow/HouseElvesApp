import Foundation
import SwiftUI

// MARK: - Agents

/// What an agent does: its skill and tool access. Defined by the server.
/// New roles can appear at any time as the orchestrator creates specialists.
struct AgentRole: Hashable, Sendable, Identifiable, Codable {
    let id: String
    let title: String
    let toolSummary: String
    let defaultSymbol: String
    /// Index into the app's color palette.
    let paletteIndex: Int
    /// Tap-to-send prompts shown in an empty chat.
    let sampleRequests: [String]

    var isOrchestrator: Bool { id == Self.orchestrator.id }

    static let orchestrator = AgentRole(
        id: "orchestrator",
        title: "Orchestrator",
        toolSummary: "Routing, shared memory, creating new agents",
        defaultSymbol: "wand.and.stars",
        paletteIndex: 0,
        sampleRequests: [
            "What's on my calendar tomorrow?",
            "Cancel Friday's team sync",
            "Push the home screen branch",
            "Research local models for tool calling",
        ]
    )
}

/// Who an agent appears to be. Fully user-editable, stored server-side, separate from the role.
struct Persona: Sendable, Equatable, Codable {
    var name: String
    /// SF Symbol shown when there is no photo.
    var avatarSymbol: String
    var tone: String
    /// Optional photo (small JPEG). Takes priority over the symbol.
    var avatarImageData: Data? = nil
}

enum AgentStatus: String, Sendable, Equatable, Codable {
    case idle, working, needsApproval, hasResult
}

struct Agent: Identifiable, Sendable, Equatable, Codable {
    let id: UUID
    let role: AgentRole
    var persona: Persona
    var status: AgentStatus = .idle
    /// Short italic line like "running calendar search".
    var statusLine: String? = nil
}

// MARK: - Tasks

enum TaskState: String, Sendable, Equatable, Codable {
    case running, waitingApproval, done, cancelled

    var title: String {
        switch self {
        case .running: "Running"
        case .waitingApproval: "Approval"
        case .done: "Done"
        case .cancelled: "Cancelled"
        }
    }
}

struct LogEntry: Identifiable, Sendable, Equatable, Codable {
    enum Kind: String, Sendable, Codable {
        case thought, toolCall, result, approval
    }

    var id = UUID()
    let date: Date
    let kind: Kind
    let text: String
}

struct AgentTask: Identifiable, Sendable, Equatable, Codable {
    let id: UUID
    let agentID: UUID
    /// The chat the request came from.
    let threadID: UUID
    var title: String
    var state: TaskState
    let startedAt: Date
    var log: [LogEntry]
    /// When Dobby handed this off: the chat you asked in. The work itself lives in the agent's chat.
    var originThreadID: UUID? = nil

    enum CodingKeys: String, CodingKey {
        case id, title, state, startedAt, log
        case agentID = "agentId"
        case threadID = "threadId"
        case originThreadID = "originThreadId"
    }
}

// MARK: - Chat

/// One chat with one agent. Every agent has a main chat whose id is the agent's own id,
/// and can have more, like chats in any chat app. What's said in a chat stays there.
struct Conversation: Identifiable, Sendable, Equatable {
    let id: UUID
    let agentID: UUID
    var title: String
    let createdAt: Date
    var updatedAt: Date
    /// A temporary helper's working chat: shown under its task, not in your chats.
    var hidden: Bool = false
    /// The project this chat belongs to: its brief and files are in every elf's prompt here.
    var projectID: UUID? = nil
    /// You chose "Trust this chat": risky actions here go ahead without asking. Ends when the
    /// server restarts or you stop it.
    var trusted: Bool = false

    var isMain: Bool { id == agentID }

    static func main(for agent: Agent) -> Conversation {
        Conversation(id: agent.id, agentID: agent.id, title: "Main chat", createdAt: .now, updatedAt: .distantPast)
    }
}

/// A file or picture shared in a chat. The bytes stay on the server until you open it.
struct Attachment: Identifiable, Sendable, Equatable, Hashable {
    let id: UUID
    let name: String
    let mimeType: String
    let size: Int

    var isImage: Bool { mimeType.hasPrefix("image/") }

    var symbol: String {
        if isImage { return "photo" }
        if mimeType == "application/pdf" { return "doc.richtext" }
        if mimeType.hasPrefix("text/") || mimeType.contains("json") { return "doc.text" }
        if mimeType.hasPrefix("audio/") { return "waveform" }
        return "doc"
    }

    var sizeText: String { ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file) }
}

/// A file you're about to send, before the server has it.
struct OutgoingFile: Identifiable, Sendable, Equatable {
    let id = UUID()
    let name: String
    let mimeType: String
    let data: Data

    var isImage: Bool { mimeType.hasPrefix("image/") }
}

/// What voice features the server offers (Whisper, a neural voice). The phone fills in the rest.
struct VoiceCapabilities: Sendable, Equatable {
    var transcribe = false
    var speak = false
}

struct ChatMessage: Identifiable, Sendable, Equatable {
    enum Sender: Sendable, Equatable {
        case user
        case agent(UUID)
    }

    let id: UUID
    /// The conversation this message lives in (an agent's main chat has the agent's id).
    let threadID: UUID
    let sender: Sender
    let text: String
    let date: Date
    var attachments: [Attachment] = []
    /// A plan the elf is waiting on you for: the chat shows Go and Change under it.
    var isPlan = false
    /// For a reply: how long it took and how much of the model's context it used.
    var usage: ReplyUsage? = nil
}

struct ReplyUsage: Sendable, Equatable, Decodable {
    let seconds: Double
    let modelCalls: Int
    let contextTokens: Int
    let contextLimit: Int?

    /// "12.3 s · 8.2k of 64k context"
    var line: String {
        var parts = [UsageFormat.duration(seconds)]
        if contextTokens > 0 {
            parts.append(contextLimit.map { "\(UsageFormat.tokens(contextTokens)) of \(UsageFormat.tokens($0)) context" }
                         ?? "\(UsageFormat.tokens(contextTokens)) context")
        }
        if modelCalls > 1 { parts.append("\(modelCalls) steps") }
        return parts.joined(separator: " \u{00B7} ")
    }
}

// MARK: - Approvals

enum RiskTier: Int, Sendable, Codable {
    case read, lowWrite, risky, dangerous

    var title: String {
        switch self {
        case .read: "Read"
        case .lowWrite: "Low-risk write"
        case .risky: "Needs approval"
        case .dangerous: "Needs Face ID"
        }
    }
}

struct Approval: Identifiable, Sendable, Equatable {
    enum Kind: Sendable, Equatable {
        /// An agent wants to take a risky action.
        case action
        /// The orchestrator wants to create a new specialist. Holds the proposed agent.
        case newAgent(Agent)
    }

    let id: UUID
    let kind: Kind
    /// The agent asking: the worker for an action, the orchestrator for a new agent.
    let agentID: UUID
    /// The task this approval pauses, if any.
    let taskID: UUID?
    let threadID: UUID
    let action: String
    let detail: String
    let tier: RiskTier

    var requiresFaceID: Bool { tier == .dangerous }
    /// "Approve and trust this chat" covers ordinary risky actions; Face ID ones and new elves always ask.
    var canTrustChat: Bool { proposedAgent == nil && !requiresFaceID }

    var proposedAgent: Agent? {
        if case let .newAgent(agent) = kind { return agent }
        return nil
    }
}

// MARK: - Long-term memory

/// One lesson, standing instruction or fact the elves saved for the whole team.
struct MemoryEntry: Identifiable, Sendable, Equatable {
    let id: Int
    let text: String
    let savedAt: Date
}

// MARK: - Activity log

/// One line of the server's action log: something an agent said, thought or did.
struct ActivityEntry: Identifiable, Sendable {
    let id = UUID()
    let date: Date
    let kind: String
    let agent: String?
    let summary: String
    /// Everything else in the entry, for the detail view.
    let fields: [Field]

    struct Field: Hashable, Sendable {
        let key: String
        let value: String
    }

    init(json: [String: Any]) {
        date = (json["at"] as? String).flatMap(ServerJSON.parseDate) ?? .now
        kind = json["kind"] as? String ?? "event"
        agent = json["agent"] as? String
        let tool = json["tool"] as? String
        let text = (json["text"] ?? json["reply"] ?? json["request"] ?? json["action"] ?? json["error"]) as? String
        summary = [tool, text].compactMap { $0 }.joined(separator: ": ")
        fields = json.filter { !["at", "kind"].contains($0.key) }
            .map { Field(key: $0.key, value: Self.describe($0.value)) }
            .sorted { $0.key < $1.key }
    }

    var title: String {
        switch kind {
        case "message_in": "You said"
        case "message_out": "\(agent ?? "An agent") said"
        case "model_call": "\(agent ?? "Model") thought"
        case "tool_call": "\(agent ?? "An agent") used a tool"
        case "tool_refused": "Tool refused"
        case "approval_requested": "Asked for approval"
        case "approval_answered": "Approval answered"
        case "handoff_started": "Handed off"
        case "handoff_finished": "Hand-off finished"
        case "agent_created": "New agent"
        case "error", "model_error": "Error"
        default: kind.replacingOccurrences(of: "_", with: " ").capitalized
        }
    }

    /// "7.3s" for steps that report how long they took.
    var duration: String? {
        guard let value = fields.first(where: { $0.key == "seconds" })?.value, let seconds = Double(value) else { return nil }
        return seconds < 1 ? String(format: "%.0f ms", seconds * 1000) : String(format: "%.1fs", seconds)
    }

    func field(_ key: String) -> String? { fields.first { $0.key == key }?.value }

    var isProblem: Bool { kind.contains("error") || kind == "tool_refused" || fields.contains { $0.key == "error" } }

    private static func describe(_ value: Any) -> String {
        if let text = value as? String { return text }
        if JSONSerialization.isValidJSONObject(value),
           let data = try? JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys]) {
            return String(decoding: data, as: UTF8.self)
        }
        return String(describing: value)
    }
}

// MARK: - Events from the server

/// Everything the server knows, sent when the app connects. Replaces local state.
struct Snapshot: Sendable {
    var agents: [Agent]
    var tasks: [AgentTask]
    var approvals: [Approval]
    var messages: [ChatMessage]
    var conversations: [Conversation] = []
}

enum ConnectionState: Sendable, Equatable {
    case demo
    case connecting
    case connected
    case offline(String)
}

enum BackendEvent: Sendable {
    /// The full picture: sent first, and again after every reconnect.
    case snapshot(Snapshot)
    case connection(ConnectionState)
    case agentStatus(agentID: UUID, status: AgentStatus, line: String?)
    /// A new specialist exists. It shows up on the home screen and in Agents.
    case agentCreated(Agent)
    /// Someone renamed an agent or changed its photo, maybe on another device.
    case agentUpdated(Agent)
    /// An agent's chat and tasks were cleared.
    case agentReset(UUID)
    /// A specialist was deleted.
    case agentRemoved(UUID)
    case message(ChatMessage)
    /// Messages taken back when you edit one of yours or retry a reply.
    case messagesRemoved(threadID: UUID, ids: [UUID])
    /// A reply as it's being written, so it appears word by word. Empty text: drop it.
    case draft(threadID: UUID, agentID: UUID?, text: String)
    /// The server asks the iPhone for its own data (calendar, contacts, Health) for an elf's tool call.
    case phoneRequest(id: String, kind: String, argumentsJSON: String)
    /// A chat was opened, renamed, or got a new message.
    case conversation(Conversation)
    /// A chat was deleted, with its messages.
    case conversationRemoved(UUID)
    case task(AgentTask)
    case approvalRequested(Approval)
    /// The server owns approvals, so a resolution anywhere clears it everywhere.
    case approvalResolved(UUID)
    /// A plan was created or updated.
    case plan(Plan)
    /// A plan was deleted.
    case planRemoved(UUID)
    /// A status pill: short text shown while work happens.
    case planStatusPill(planID: UUID, agentID: UUID?, text: String)
}


/// One toolset as it stands for one elf, for choosing its tools in Settings.
struct ToolsetChoice: Identifiable, Hashable, Sendable {
    let name: String
    let title: String
    let detail: String
    /// Given to this elf in the app or by Dobby; switchable.
    var granted: Bool
    /// Given to this elf's role in mcp.json; always on, changed only there.
    let fromConfig: Bool
    /// Who has it now if not this elf ("Dobby", another elf), so you know what moves.
    let heldBy: String?
    let toolCount: Int

    var id: String { name }
}

/// Something an elf does on its own on a schedule. The server works out the times.
struct ScheduledTask: Identifiable, Sendable, Equatable, Decodable {
    enum Repeat: String, Sendable, Codable, CaseIterable {
        case once, daily, weekdays, weekly, hourly

        var title: String {
            switch self {
            case .once: "Once"
            case .daily: "Every day"
            case .weekdays: "Weekdays"
            case .weekly: "Every week"
            case .hourly: "Every few hours"
            }
        }
    }

    static let weekdays = ["Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday"]

    let id: UUID
    let title: String
    let request: String
    let agentID: UUID
    let repeatKind: Repeat
    var enabled: Bool
    let nextRun: Date?
    /// "Every Monday at 9:00", from the server.
    let summary: String

    private enum CodingKeys: String, CodingKey {
        case id, title, request, agentId, `repeat`, enabled, nextRun, summary
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(UUID.self, forKey: .id)
        title = try values.decode(String.self, forKey: .title)
        request = try values.decode(String.self, forKey: .request)
        agentID = try values.decode(UUID.self, forKey: .agentId)
        repeatKind = (try? values.decode(Repeat.self, forKey: .`repeat`)) ?? .daily
        enabled = try values.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        nextRun = try values.decodeIfPresent(Date.self, forKey: .nextRun)
        summary = try values.decodeIfPresent(String.self, forKey: .summary) ?? ""
    }
}

/// One message search found, with the chat it's in.
struct SearchResult: Identifiable, Sendable, Decodable {
    let message: ChatMessage
    let chatTitle: String
    let agentID: UUID
    /// The part of the message around what you searched for.
    let snippet: String

    var id: UUID { message.id }

    private enum CodingKeys: String, CodingKey { case message, chatTitle, agentId, snippet }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        message = try values.decode(ChatMessage.self, forKey: .message)
        chatTitle = try values.decode(String.self, forKey: .chatTitle)
        agentID = try values.decode(UUID.self, forKey: .agentId)
        snippet = try values.decode(String.self, forKey: .snippet)
    }
}

/// A file an elf changed (the contents stay on the server until you open the diff).
struct FileChangeSummary: Identifiable, Sendable, Equatable, Decodable {
    enum Kind: String, Sendable, Decodable {
        case created, edited, deleted
    }

    let id: UUID
    let path: String
    let kind: Kind
    let added: Int
    let removed: Int
    /// False for big or binary files: listed, but no diff and no undo.
    let kept: Bool
    let undone: Bool
    let agentID: UUID
    let createdAt: Date

    var name: String { (path as NSString).lastPathComponent }

    var symbol: String {
        switch kind {
        case .created: "doc.badge.plus"
        case .edited: "doc.badge.ellipsis"
        case .deleted: "doc.badge.minus"
        }
    }

    var tint: Color {
        switch kind {
        case .created: .green
        case .edited: .orange
        case .deleted: .red
        }
    }

    private enum CodingKeys: String, CodingKey { case id, path, kind, added, removed, kept, undone, agentId, createdAt }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(UUID.self, forKey: .id)
        path = try values.decode(String.self, forKey: .path)
        kind = try values.decode(Kind.self, forKey: .kind)
        added = try values.decodeIfPresent(Int.self, forKey: .added) ?? 0
        removed = try values.decodeIfPresent(Int.self, forKey: .removed) ?? 0
        kept = try values.decodeIfPresent(Bool.self, forKey: .kept) ?? true
        undone = try values.decodeIfPresent(Bool.self, forKey: .undone) ?? false
        agentID = try values.decode(UUID.self, forKey: .agentId)
        createdAt = try values.decode(Date.self, forKey: .createdAt)
    }
}

/// A shared brief and files that every chat in the project starts with.
struct Project: Identifiable, Sendable, Equatable, Decodable {
    let id: UUID
    var name: String
    var brief: String
    var files: [Attachment]

    private enum CodingKeys: String, CodingKey { case id, name, brief, files }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(UUID.self, forKey: .id)
        name = try values.decode(String.self, forKey: .name)
        brief = try values.decodeIfPresent(String.self, forKey: .brief) ?? ""
        files = try values.decodeIfPresent([Attachment].self, forKey: .files) ?? []
    }
}

/// Model calls over a period, from the server's action log.
struct UsageSummary: Sendable, Decodable {
    struct Day: Identifiable, Sendable, Decodable {
        let day: String
        let modelCalls: Int
        let seconds: Double
        var id: String { day }

        var title: String {
            // "2027-01-04", a day where you are: built in the local calendar so it can't slip a day.
            let parts = day.split(separator: "-").compactMap { Int($0) }
            guard parts.count == 3, let date = Calendar.current.date(
                from: DateComponents(year: parts[0], month: parts[1], day: parts[2])) else { return day }
            return date.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())
        }
    }

    struct Elf: Identifiable, Sendable, Decodable {
        let name: String
        let modelCalls: Int
        let seconds: Double
        let biggestContext: Int
        var id: String { name }

        private enum CodingKeys: String, CodingKey { case agent, modelCalls, seconds, biggestContext }

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            name = try values.decode(String.self, forKey: .agent)
            modelCalls = try values.decode(Int.self, forKey: .modelCalls)
            seconds = try values.decode(Double.self, forKey: .seconds)
            biggestContext = try values.decode(Int.self, forKey: .biggestContext)
        }
    }

    let days: [Day]
    let agents: [Elf]
    let modelCalls: Int
    let averageSeconds: Double
    let contextLimit: Int?
}

// MARK: - Plans

enum PlanStatus: String, Sendable, Equatable, Codable {
    case draft
    case pendingApproval
    case approved
    case executing
    case completed
    case cancelled
    case failed

    var title: String {
        switch self {
        case .draft: "Draft"
        case .pendingApproval: "Pending Approval"
        case .approved: "Approved"
        case .executing: "Executing"
        case .completed: "Completed"
        case .cancelled: "Cancelled"
        case .failed: "Failed"
        }
    }

    var tint: Color {
        switch self {
        case .draft: .gray
        case .pendingApproval: .orange
        case .approved: .blue
        case .executing: .purple
        case .completed: .green
        case .cancelled: .gray
        case .failed: .red
        }
    }
}

enum StepStatus: String, Sendable, Equatable, Codable {
    case pending
    case running
    case waitingApproval
    case completed
    case failed
    case skipped

    var title: String {
        switch self {
        case .pending: "Pending"
        case .running: "Running"
        case .waitingApproval: "Waiting Approval"
        case .completed: "Completed"
        case .failed: "Failed"
        case .skipped: "Skipped"
        }
    }

    var tint: Color {
        switch self {
        case .pending: .gray
        case .running: .blue
        case .waitingApproval: .orange
        case .completed: .green
        case .failed: .red
        case .skipped: .gray
        }
    }
}

struct PlanStep: Identifiable, Sendable, Equatable, Codable {
    let id: UUID
    let order: Int
    var title: String
    var description: String
    var status: StepStatus
    var agentID: UUID?
    var statusLine: String?
    var fileChanges: [UUID]
    var startedAt: Date?
    var completedAt: Date?
    var error: String?

    private enum CodingKeys: String, CodingKey {
        case id, order, title, description, status
        case agentID = "agentId"
        case statusLine = "statusLine"
        case fileChanges = "fileChanges"
        case startedAt = "startedAt"
        case completedAt = "completedAt"
        case error
    }
}

struct Plan: Identifiable, Sendable, Equatable, Codable {
    let id: UUID
    let createdBy: UUID
    let threadID: UUID
    var title: String
    var description: String
    var status: PlanStatus
    var steps: [PlanStep]
    let createdAt: Date
    var updatedAt: Date

    private enum CodingKeys: String, CodingKey {
        case id
        case createdBy = "createdBy"
        case threadID = "threadId"
        case title, description, status, steps
        case createdAt = "createdAt"
        case updatedAt = "updatedAt"
    }
}
