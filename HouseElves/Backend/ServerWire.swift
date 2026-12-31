import Foundation

// How the app reads and writes the server's JSON. Field names match the server
// (see docs/API.md in the backend), which sends camelCase and ISO 8601 dates.

nonisolated enum ServerJSON {
    static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let text = try decoder.singleValueContainer().decode(String.self)
            if let date = parseDate(text) { return date }
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
                                                    debugDescription: "Not an ISO 8601 date: \(text)"))
        }
        return decoder
    }

    static func encoder() -> JSONEncoder {
        JSONEncoder()
    }

    /// The server sends microseconds ("…59.123456Z"); Apple's parser wants at most milliseconds.
    static func parseDate(_ text: String) -> Date? {
        var trimmed = text
        if let dot = text.firstIndex(of: "."),
           let zone = text[dot...].firstIndex(where: { $0 == "Z" || $0 == "+" || $0 == "-" }) {
            let fraction = text[text.index(after: dot)..<zone].prefix(3)
            trimmed = String(text[..<dot]) + "." + fraction + String(text[zone...])
        }
        let withFraction = ISO8601DateFormatter()
        withFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = withFraction.date(from: trimmed) { return date }
        return ISO8601DateFormatter().date(from: trimmed)
    }
}

// MARK: - Shapes that differ from the Swift models

extension ChatMessage: Decodable {
    private enum CodingKeys: String, CodingKey {
        case id, threadId, sender, text, date, attachments, plan, usage
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let sender = try values.decode(String.self, forKey: .sender)
        self.init(
            id: try values.decode(UUID.self, forKey: .id),
            threadID: try values.decode(UUID.self, forKey: .threadId),
            sender: sender == "user" ? .user : .agent(UUID(uuidString: sender) ?? UUID()),
            text: try values.decode(String.self, forKey: .text),
            date: try values.decode(Date.self, forKey: .date),
            attachments: try values.decodeIfPresent([Attachment].self, forKey: .attachments) ?? [],
            isPlan: try values.decodeIfPresent(Bool.self, forKey: .plan) ?? false,
            usage: try? values.decodeIfPresent(ReplyUsage.self, forKey: .usage)
        )
    }
}

extension Attachment: Decodable {
    private enum CodingKeys: String, CodingKey { case id, name, mimeType, size }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            id: try values.decode(UUID.self, forKey: .id),
            name: try values.decode(String.self, forKey: .name),
            mimeType: try values.decode(String.self, forKey: .mimeType),
            size: try values.decode(Int.self, forKey: .size)
        )
    }
}

extension Conversation: Decodable {
    private enum CodingKeys: String, CodingKey {
        case id, agentId, title, createdAt, updatedAt, hidden, trusted, projectId
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            id: try values.decode(UUID.self, forKey: .id),
            agentID: try values.decode(UUID.self, forKey: .agentId),
            title: try values.decode(String.self, forKey: .title),
            createdAt: try values.decode(Date.self, forKey: .createdAt),
            updatedAt: try values.decode(Date.self, forKey: .updatedAt),
            hidden: try values.decodeIfPresent(Bool.self, forKey: .hidden) ?? false,
            projectID: try values.decodeIfPresent(UUID.self, forKey: .projectId),
            trusted: try values.decodeIfPresent(Bool.self, forKey: .trusted) ?? false
        )
    }
}

extension Approval: Decodable {
    private enum CodingKeys: String, CodingKey {
        case id, kind, agentId, taskId, threadId, action, detail, tier, proposedAgent
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let proposed = try values.decodeIfPresent(Agent.self, forKey: .proposedAgent)
        let kindName = try values.decode(String.self, forKey: .kind)
        self.init(
            id: try values.decode(UUID.self, forKey: .id),
            kind: kindName == "newAgent" ? .newAgent(proposed ?? Self.missingAgent) : .action,
            agentID: try values.decode(UUID.self, forKey: .agentId),
            taskID: try values.decodeIfPresent(UUID.self, forKey: .taskId),
            threadID: try values.decode(UUID.self, forKey: .threadId),
            action: try values.decode(String.self, forKey: .action),
            detail: try values.decode(String.self, forKey: .detail),
            tier: try values.decode(RiskTier.self, forKey: .tier)
        )
    }

    private static let missingAgent = Agent(
        id: UUID(), role: .orchestrator, persona: Persona(name: "New agent", avatarSymbol: "sparkles", tone: "")
    )
}

/// The snapshot as the server sends it. Messages come separately, per chat.
struct ServerSnapshot: Decodable {
    let agents: [Agent]
    let approvals: [Approval]
    let tasks: [AgentTask]
    let conversations: [Conversation]

    private enum CodingKeys: String, CodingKey { case agents, approvals, tasks, conversations }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        agents = try values.decode([Agent].self, forKey: .agents)
        approvals = try values.decode([Approval].self, forKey: .approvals)
        tasks = try values.decode([AgentTask].self, forKey: .tasks)
        // Servers from before multiple chats don't send this.
        conversations = try values.decodeIfPresent([Conversation].self, forKey: .conversations) ?? []
    }
}

/// One WebSocket frame: `{"type": ..., "payload": {...}}`.
enum ServerFrame: Decodable {
    case snapshot(ServerSnapshot)
    case event(BackendEvent)
    case unknown(String)

    private enum Envelope: String, CodingKey { case type, payload }
    private enum Payload: CodingKey {
        case agentId, status, line, agent, message, task, approval, id, conversation, threadId, text, kind,
             argumentsJson, ids, plan, planId
        
        var stringValue: String {
            switch self {
            case .agentId: return "agentId"
            case .status: return "status"
            case .line: return "line"
            case .agent: return "agent"
            case .message: return "message"
            case .task: return "task"
            case .approval: return "approval"
            case .id: return "id"
            case .conversation: return "conversation"
            case .threadId: return "threadId"
            case .text: return "text"
            case .kind: return "kind"
            case .argumentsJson: return "argumentsJson"
            case .ids: return "ids"
            case .plan: return "plan"
            case .planId: return "planId"
            }
        }
        
        init?(stringValue: String) {
            switch stringValue {
            case "agentId": self = .agentId
            case "status": self = .status
            case "line": self = .line
            case "agent": self = .agent
            case "message": self = .message
            case "task": self = .task
            case "approval": self = .approval
            case "id": self = .id
            case "conversation": self = .conversation
            case "threadId": self = .threadId
            case "text": self = .text
            case "kind": self = .kind
            case "argumentsJson": self = .argumentsJson
            case "ids": self = .ids
            case "plan": self = .plan
            case "planId": self = .planId
            default: return nil
            }
        }
        
        var intValue: Int? { nil }
        
        init?(intValue: Int) { nil }
    }

    init(from decoder: Decoder) throws {
        let envelope = try decoder.container(keyedBy: Envelope.self)
        let type = try envelope.decode(String.self, forKey: .type)

        if type == "snapshot" {
            self = .snapshot(try envelope.decode(ServerSnapshot.self, forKey: .payload))
            return
        }

        let payload = try envelope.nestedContainer(keyedBy: Payload.self, forKey: .payload)
        switch type {
        case "agentStatus":
            self = .event(.agentStatus(
                agentID: try payload.decode(UUID.self, forKey: .agentId),
                status: try payload.decode(AgentStatus.self, forKey: .status),
                line: try payload.decodeIfPresent(String.self, forKey: .line)
            ))
        case "agentCreated":
            self = .event(.agentCreated(try payload.decode(Agent.self, forKey: .agent)))
        case "agentUpdated":
            self = .event(.agentUpdated(try payload.decode(Agent.self, forKey: .agent)))
        case "message":
            self = .event(.message(try payload.decode(ChatMessage.self, forKey: .message)))
        case "phoneRequest":
            self = .event(.phoneRequest(id: try payload.decode(String.self, forKey: .id),
                                        kind: try payload.decode(String.self, forKey: .kind),
                                        argumentsJSON: try payload.decodeIfPresent(String.self, forKey: .argumentsJson)
                                            ?? "{}"))
        case "draft":
            self = .event(.draft(threadID: try payload.decode(UUID.self, forKey: .threadId),
                                 agentID: try payload.decodeIfPresent(UUID.self, forKey: .agentId),
                                 text: try payload.decodeIfPresent(String.self, forKey: .text) ?? ""))
        case "task":
            self = .event(.task(try payload.decode(AgentTask.self, forKey: .task)))
        case "approvalRequested":
            self = .event(.approvalRequested(try payload.decode(Approval.self, forKey: .approval)))
        case "approvalResolved":
            self = .event(.approvalResolved(try payload.decode(UUID.self, forKey: .id)))
        case "messagesRemoved":
            self = .event(.messagesRemoved(threadID: try payload.decode(UUID.self, forKey: .threadId),
                                           ids: try payload.decode([UUID].self, forKey: .ids)))
        case "agentReset":
            self = .event(.agentReset(try payload.decode(UUID.self, forKey: .id)))
        case "agentRemoved":
            self = .event(.agentRemoved(try payload.decode(UUID.self, forKey: .id)))
        case "conversation":
            self = .event(.conversation(try payload.decode(Conversation.self, forKey: .conversation)))
        case "conversationRemoved":
            self = .event(.conversationRemoved(try payload.decode(UUID.self, forKey: .id)))
        case "plan":
            self = .event(.plan(try payload.decode(Plan.self, forKey: .plan)))
        case "planRemoved":
            self = .event(.planRemoved(try payload.decode(UUID.self, forKey: .id)))
        case "planStatusPill":
            self = .event(.planStatusPill(
                planID: try payload.decode(UUID.self, forKey: .planId),
                agentID: try payload.decodeIfPresent(UUID.self, forKey: .agentId),
                text: try payload.decode(String.self, forKey: .text)
            ))
        default:
            // A newer server may send events this version doesn't know yet.
            self = .unknown(type)
        }
    }
}
