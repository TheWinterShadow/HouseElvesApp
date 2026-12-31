import Foundation
import os

/// Talks to the House Elves server: REST for actions, one WebSocket for live events.
/// The server is the source of truth. On every (re)connect it sends a snapshot of all
/// agents, tasks and approvals, and the app loads each chat's history, so a new phone or
/// a reinstall comes back exactly where you left off.
final class LiveBackend: BackendClient {
    enum Problem: LocalizedError {
        case wrongToken
        case server(Int, String)
        case insecureAddress
        case unreachable(String)

        var errorDescription: String? {
            switch self {
            case .wrongToken: "The server didn't accept that token."
            case let .server(code, message): code == 400 || code == 409 ? message : "The server answered \(code): \(message)"
            case .insecureAddress: "Use an https address, like the one `tailscale serve` gives you."
            case let .unreachable(reason): "Can't reach the server. \(reason)"
            }
        }
    }

    let baseURL: URL
    var echoesUserMessages: Bool { true }

    private let token: String
    private let session = URLSession(configuration: .default)
    private var appIsActive = true
    private weak var liveSocket: URLSessionWebSocketTask?
    private let log = Logger(subsystem: "HouseElves", category: "LiveBackend")

    init(baseURL: URL, token: String) {
        self.baseURL = baseURL
        self.token = token
    }

    /// Settings calls this before saving: is it reachable, and is the token right?
    static func check(baseURL: URL, token: String) async throws {
        _ = try await LiveBackend(baseURL: baseURL, token: token).snapshot()
    }

    // MARK: BackendClient

    func events() -> AsyncStream<BackendEvent> {
        AsyncStream { continuation in
            let work = Task {
                await self.stayConnected(continuation)
                continuation.finish()
            }
            continuation.onTermination = { _ in work.cancel() }
        }
    }

    func send(_ text: String, in threadID: UUID) async throws {
        try await send(text, in: threadID, attachments: [])
    }

    func send(_ text: String, in threadID: UUID, attachments: [OutgoingFile]) async throws {
        let files: [[String: Any]] = attachments.map {
            ["name": $0.name, "mimeType": $0.mimeType, "data": $0.data.base64EncodedString()]
        }
        var body: [String: Any] = ["text": text, "attachments": files,
                                   "timeZone": TimeZone.current.identifier, "locale": Locale.current.identifier]
        body["location"] = LocationProvider.shared.payload
        LocationProvider.shared.refreshIfStale()  // Fresher for the next message.
        _ = try await call("POST", "threads/\(threadID.uuidString.lowercased())/messages",
                           json: body, timeout: attachments.isEmpty ? 15 : 120)
    }

    func fileData(_ attachment: Attachment) async throws -> Data {
        try await call("GET", "files/\(attachment.id.uuidString.lowercased())", timeout: 120)
    }

    func voiceCapabilities() async -> VoiceCapabilities {
        guard let data = try? await call("GET", "voice"),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return VoiceCapabilities()
        }
        return VoiceCapabilities(transcribe: json["transcribe"] as? Bool ?? false,
                                 speak: json["speak"] as? Bool ?? false)
    }

    func transcribe(_ audio: Data, mimeType: String) async throws -> String {
        let data = try await call("POST", "voice/transcribe", body: audio, contentType: mimeType, timeout: 60)
        let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        return json?["text"] as? String ?? ""
    }

    func speech(for text: String) async throws -> Data {
        try await call("POST", "voice/speak", json: ["text": text], timeout: 60)
    }

    func resolve(approvalID: UUID, approved: Bool, trustChat: Bool) async throws {
        do {
            _ = try await call("POST", "approvals/\(approvalID.uuidString.lowercased())",
                               json: ["approved": approved, "trustChat": trustChat])
        } catch Problem.server(404, _) {
            // Already answered, from another device or a notification. Nothing to do.
        }
    }

    func updatePersona(_ persona: Persona, for agentID: UUID) async throws {
        let body = try ServerJSON.encoder().encode(persona)
        _ = try await call("PUT", "agents/\(agentID.uuidString.lowercased())/persona", body: body)
    }

    func newConversation(with agentID: UUID) async throws -> Conversation {
        let data = try await call("POST", "agents/\(agentID.uuidString.lowercased())/conversations", json: [:])
        return try ServerJSON.decoder().decode(Conversation.self, from: data)
    }

    /// The server holds pushes while the app is open in front of you on any device. It hears
    /// that over the live connection: on connect, on every change, and again with each
    /// keep-alive ping, so a phone the system suspends without a word soon stops counting.
    func setAppActive(_ active: Bool) {
        appIsActive = active
        if let liveSocket { Self.sendPresence(active, on: liveSocket) }
    }

    private static func sendPresence(_ active: Bool, on socket: URLSessionWebSocketTask) {
        socket.send(.string("{\"type\":\"presence\",\"active\":\(active)}")) { _ in }
    }

    func setTrust(_ trusted: Bool, for conversation: Conversation) async throws -> Conversation {
        let data = try await call("PUT", "conversations/\(conversation.id.uuidString.lowercased())/trust",
                                  json: ["trusted": trusted])
        return try ServerJSON.decoder().decode(Conversation.self, from: data)
    }

    func resend(in threadID: UUID, messageID: UUID?, text: String?) async throws {
        let thread = threadID.uuidString.lowercased()
        if let messageID, let text {
            _ = try await call("PUT", "threads/\(thread)/messages/\(messageID.uuidString.lowercased())",
                               json: ["text": text])
        } else {
            _ = try await call("POST", "threads/\(thread)/retry", json: [:])
        }
    }

    func schedules() async throws -> [ScheduledTask] {
        try ServerJSON.decoder().decode([ScheduledTask].self, from: try await call("GET", "schedules"))
    }

    func addSchedule(_ fields: [String: Any]) async throws -> ScheduledTask {
        try ServerJSON.decoder().decode(ScheduledTask.self, from: try await call("POST", "schedules", json: fields))
    }

    func setSchedule(_ id: UUID, enabled: Bool) async throws -> ScheduledTask {
        let data = try await call("PUT", "schedules/\(id.uuidString.lowercased())", json: ["enabled": enabled])
        return try ServerJSON.decoder().decode(ScheduledTask.self, from: data)
    }

    func deleteSchedule(_ id: UUID) async throws {
        _ = try await call("DELETE", "schedules/\(id.uuidString.lowercased())")
    }

    func runSchedule(_ id: UUID) async throws -> UUID? {
        let data = try await call("POST", "schedules/\(id.uuidString.lowercased())/run", json: [:])
        let body = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        return (body?["conversationId"] as? String).flatMap(UUID.init(uuidString:))
    }

    func search(_ query: String) async throws -> [SearchResult] {
        let data = try await call("GET", "search", query: [URLQueryItem(name: "q", value: query)])
        return try ServerJSON.decoder().decode([SearchResult].self, from: data)
    }

    func fileChanges(in threadID: UUID) async throws -> [FileChangeSummary] {
        let data = try await call("GET", "threads/\(threadID.uuidString.lowercased())/changes")
        return try ServerJSON.decoder().decode([FileChangeSummary].self, from: data)
    }

    func fileChangeDiff(_ id: UUID) async throws -> String {
        let data = try await call("GET", "changes/\(id.uuidString.lowercased())")
        return ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["diff"] as? String ?? ""
    }

    func undoFileChange(_ id: UUID) async throws -> FileChangeSummary {
        let data = try await call("POST", "changes/\(id.uuidString.lowercased())/undo", json: [:])
        return try ServerJSON.decoder().decode(FileChangeSummary.self, from: data)
    }

    func projects() async throws -> [Project] {
        try ServerJSON.decoder().decode([Project].self, from: try await call("GET", "projects"))
    }

    func saveProject(id: UUID?, name: String, brief: String) async throws -> Project {
        let fields: [String: Any] = ["name": name, "brief": brief]
        let data = if let id {
            try await call("PUT", "projects/\(id.uuidString.lowercased())", json: fields)
        } else {
            try await call("POST", "projects", json: fields)
        }
        return try ServerJSON.decoder().decode(Project.self, from: data)
    }

    func deleteProject(_ id: UUID) async throws {
        _ = try await call("DELETE", "projects/\(id.uuidString.lowercased())")
    }

    func addProjectFile(_ file: OutgoingFile, to projectID: UUID) async throws -> Project {
        let data = try await call("POST", "projects/\(projectID.uuidString.lowercased())/files",
                                  json: ["name": file.name, "mimeType": file.mimeType,
                                         "data": file.data.base64EncodedString()], timeout: 120)
        return try ServerJSON.decoder().decode(Project.self, from: data)
    }

    func removeProjectFile(_ fileID: UUID, from projectID: UUID) async throws -> Project {
        let data = try await call(
            "DELETE", "projects/\(projectID.uuidString.lowercased())/files/\(fileID.uuidString.lowercased())")
        return try ServerJSON.decoder().decode(Project.self, from: data)
    }

    func moveChat(_ conversationID: UUID, toProject projectID: UUID?) async throws -> Conversation {
        let data = try await call("PUT", "conversations/\(conversationID.uuidString.lowercased())/project",
                                  json: ["projectId": projectID.map { $0.uuidString.lowercased() as Any } ?? NSNull()])
        return try ServerJSON.decoder().decode(Conversation.self, from: data)
    }

    func newConversation(with agentID: UUID, projectID: UUID?) async throws -> Conversation {
        let data = try await call("POST", "agents/\(agentID.uuidString.lowercased())/conversations",
                                  json: ["projectId": projectID.map { $0.uuidString.lowercased() as Any } ?? NSNull()])
        return try ServerJSON.decoder().decode(Conversation.self, from: data)
    }

    func usage(days: Int) async throws -> UsageSummary {
        let data = try await call("GET", "usage", query: [URLQueryItem(name: "days", value: String(days))])
        return try ServerJSON.decoder().decode(UsageSummary.self, from: data)
    }

    func stop(in conversationID: UUID) async throws {
        _ = try await call("POST", "conversations/\(conversationID.uuidString.lowercased())/stop", json: [:])
    }

    func deleteConversation(_ conversationID: UUID) async throws {
        do {
            _ = try await call("DELETE", "conversations/\(conversationID.uuidString.lowercased())")
        } catch Problem.server(404, _) {
            // Already gone.
        }
    }

    func messageTrace(_ messageID: UUID, in threadID: UUID) async throws -> [ActivityEntry] {
        let data = try await call(
            "GET", "threads/\(threadID.uuidString.lowercased())/messages/\(messageID.uuidString.lowercased())/trace")
        let entries = (try JSONSerialization.jsonObject(with: data) as? [[String: Any]]) ?? []
        return entries.map(ActivityEntry.init(json:))
    }

    func restartServer() async throws {
        _ = try await call("POST", "restart", json: [:], timeout: 90)
    }

    func registerPushToken(_ token: String) async throws {
        _ = try await call("POST", "devices", json: ["token": token])
    }

    func shutdownServer() async throws {
        _ = try await call("POST", "shutdown", json: [:])
    }

    func answerPhoneRequest(_ id: String, result: Any?, error: String?) async throws {
        var body: [String: Any] = [:]
        if let result { body["result"] = result }
        if let error { body["error"] = error }
        _ = try await call("POST", "phone/requests/\(id)", json: body, timeout: 30)
    }

    func uploadPhoneSnapshot(_ data: [String: Any]) async throws {
        _ = try await call("POST", "phone/snapshot", json: data, timeout: 30)
    }

    func toolsets(of agentID: UUID) async throws -> [ToolsetChoice] {
        Self.toolsetChoices(try await call("GET", "agents/\(agentID.uuidString.lowercased())/toolsets"))
    }

    func setToolsets(_ names: [String], of agentID: UUID) async throws -> [ToolsetChoice] {
        Self.toolsetChoices(try await call("PUT", "agents/\(agentID.uuidString.lowercased())/toolsets",
                                           json: ["toolsets": names]))
    }

    private static func toolsetChoices(_ data: Data) -> [ToolsetChoice] {
        let body = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        let rows = body?["toolsets"] as? [[String: Any]] ?? []
        return rows.compactMap { row in
            guard let name = row["name"] as? String else { return nil }
            return ToolsetChoice(name: name, title: row["title"] as? String ?? name,
                                 detail: row["description"] as? String ?? "",
                                 granted: row["granted"] as? Bool ?? false,
                                 fromConfig: row["fromConfig"] as? Bool ?? false,
                                 heldBy: row["heldBy"] as? String, toolCount: row["toolCount"] as? Int ?? 0)
        }
    }

    func testPush() async throws -> [String] {
        let data = try await call("POST", "push/test", json: [:])
        let body = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        return body?["results"] as? [String] ?? []
    }

    func sendMorningCheckIn() async throws -> UUID? {
        let data = try await call("POST", "morning", json: [:])
        let body = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        return (body?["conversationId"] as? String).flatMap(UUID.init(uuidString:))
    }

    func memoryEntries(of agentID: UUID?) async throws -> [MemoryEntry] {
        let path = agentID.map { "agents/\($0.uuidString.lowercased())/memory" } ?? "memory"
        let data = try await call("GET", path)
        let rows = (try JSONSerialization.jsonObject(with: data) as? [[String: Any]]) ?? []
        return rows.compactMap { row in
            guard let id = row["id"] as? Int, let text = row["text"] as? String else { return nil }
            let saved = (row["savedAt"] as? String).flatMap(ServerJSON.parseDate) ?? .now
            return MemoryEntry(id: id, text: text, savedAt: saved)
        }
    }

    func forgetMemory(_ id: Int) async throws {
        do {
            _ = try await call("DELETE", "memory/\(id)")
        } catch Problem.server(404, _) {
            // Already gone.
        }
    }

    func activityLog(limit: Int) async throws -> [ActivityEntry] {
        let data = try await call("GET", "logs", query: [URLQueryItem(name: "limit", value: String(limit))])
        let entries = (try JSONSerialization.jsonObject(with: data) as? [[String: Any]]) ?? []
        return entries.map(ActivityEntry.init(json:))
    }

    func resetAgent(_ agentID: UUID) async throws {
        _ = try await call("POST", "agents/\(agentID.uuidString.lowercased())/reset", json: [:])
    }

    func deleteAgent(_ agentID: UUID) async throws {
        _ = try await call("DELETE", "agents/\(agentID.uuidString.lowercased())")
    }

    func resetEverything() async throws {
        // The server wants this exact phrase, so a stray request can't wipe everything.
        _ = try await call("POST", "reset", json: ["confirm": "reset everything"])
    }

    // MARK: Staying connected

    private func stayConnected(_ out: AsyncStream<BackendEvent>.Continuation) async {
        var retryDelay: Double = 1
        while !Task.isCancelled {
            out.yield(.connection(.connecting))
            do {
                try await streamEvents(into: out)
                out.yield(.connection(.offline("The connection dropped. Reconnecting…")))
                retryDelay = 1
            } catch is CancellationError {
                return
            } catch {
                out.yield(.connection(.offline(Self.describe(error))))
            }
            try? await Task.sleep(for: .seconds(retryDelay))
            retryDelay = min(retryDelay * 2, 30)
        }
    }

    private func streamEvents(into out: AsyncStream<BackendEvent>.Continuation) async throws {
        var request = URLRequest(url: eventsURL)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let socket = session.webSocketTask(with: request)
        socket.resume()
        liveSocket = socket
        Self.sendPresence(appIsActive, on: socket)

        // A connection can die without a word (the phone changed networks, a proxy dropped it),
        // and then events stop while sending still works: your message would only show up after
        // a reconnect. A ping every 15 seconds notices within seconds and reconnects.
        let keepAlive = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(15))
                guard !Task.isCancelled else { return }
                if await !Self.answersPing(socket) {
                    log.warning("No answer to a ping; reconnecting")
                    socket.cancel(with: .goingAway, reason: nil)
                    return
                }
                if appIsActive { Self.sendPresence(true, on: socket) }
            }
        }
        defer { keepAlive.cancel() }

        try await withTaskCancellationHandler {
            defer { socket.cancel(with: .goingAway, reason: nil) }
            while true {
                let frame: ServerFrame
                do {
                    frame = try decodeFrame(try await socket.receive())
                } catch let error as DecodingError {
                    log.error("Skipping a frame the app couldn't read: \(String(describing: error))")
                    continue
                } catch {
                    if socket.closeCode.rawValue == 4401 { throw Problem.wrongToken }
                    throw error
                }

                switch frame {
                case let .snapshot(snapshot):
                    let chats = snapshot.conversations.isEmpty
                        ? snapshot.agents.map(Conversation.main(for:))
                        : snapshot.conversations
                    let messages = try await chatHistory(for: chats)
                    out.yield(.snapshot(Snapshot(agents: snapshot.agents, tasks: snapshot.tasks,
                                                 approvals: snapshot.approvals, messages: messages,
                                                 conversations: chats)))
                    out.yield(.connection(.connected))
                case let .event(event):
                    out.yield(event)
                case let .unknown(type):
                    log.info("Ignoring unknown event type \(type)")
                }
            }
        } onCancel: {
            socket.cancel(with: .goingAway, reason: nil)
        }
    }

    /// True if the server answers a ping within six seconds.
    private static func answersPing(_ socket: URLSessionWebSocketTask) async -> Bool {
        let answer = PingAnswer()
        socket.sendPing { @Sendable error in answer.set(error == nil) }
        for _ in 0..<12 {
            try? await Task.sleep(for: .milliseconds(500))
            if let alive = answer.value { return alive }
        }
        return false
    }

    private func decodeFrame(_ message: URLSessionWebSocketTask.Message) throws -> ServerFrame {
        let data: Data = switch message {
        case let .string(text): Data(text.utf8)
        case let .data(bytes): bytes
        @unknown default: Data()
        }
        return try ServerJSON.decoder().decode(ServerFrame.self, from: data)
    }

    // MARK: Loading state

    private func snapshot() async throws -> ServerSnapshot {
        try ServerJSON.decoder().decode(ServerSnapshot.self, from: try await call("GET", "snapshot"))
    }

    /// Recent messages of the most recently used chats, oldest first.
    private func chatHistory(for chats: [Conversation]) async throws -> [ChatMessage] {
        var all: [ChatMessage] = []
        for chat in chats.sorted(by: { $0.updatedAt > $1.updatedAt }).prefix(60) {
            let data = try await call("GET", "threads/\(chat.id.uuidString.lowercased())/messages")
            all += try ServerJSON.decoder().decode([ChatMessage].self, from: data)
        }
        return all.sorted { $0.date < $1.date }
    }

    // MARK: Plans

    func plans(threadID: UUID?, status: PlanStatus?) async throws -> [Plan] {
        var query: [URLQueryItem] = []
        if let threadID { query.append(URLQueryItem(name: "thread_id", value: threadID.uuidString.lowercased())) }
        if let status { query.append(URLQueryItem(name: "status", value: status.rawValue)) }
        return try ServerJSON.decoder().decode([Plan].self, from: try await call("GET", "plans", query: query))
    }

    func plan(_ planID: UUID) async throws -> Plan {
        try ServerJSON.decoder().decode(Plan.self, from: try await call("GET", "plans/\(planID.uuidString.lowercased())"))
    }

    func createPlan(title: String, description: String, steps: [PlanStep], in threadID: UUID) async throws -> Plan {
        let stepsData = try ServerJSON.encoder().encode(steps)
        let body: [String: Any] = [
            "title": title,
            "description": description,
            "steps": try JSONSerialization.jsonObject(with: stepsData)
        ]
        let data = try await call("POST", "threads/\(threadID.uuidString.lowercased())/plans", json: body)
        return try ServerJSON.decoder().decode(Plan.self, from: data)
    }

    func approvePlan(_ planID: UUID, approved: Bool) async throws {
        _ = try await call("POST", "plans/\(planID.uuidString.lowercased())/approve",
                           json: ["approved": approved])
    }

    func executePlan(_ planID: UUID) async throws {
        _ = try await call("POST", "plans/\(planID.uuidString.lowercased())/execute", json: [:])
    }

    func cancelPlan(_ planID: UUID) async throws {
        _ = try await call("POST", "plans/\(planID.uuidString.lowercased())/cancel", json: [:])
    }

    func deletePlan(_ planID: UUID) async throws {
        _ = try await call("DELETE", "plans/\(planID.uuidString.lowercased())")
    }

    // MARK: HTTP

    private var eventsURL: URL {
        var parts = URLComponents(url: baseURL.appending(path: "events"), resolvingAgainstBaseURL: false)!
        parts.scheme = parts.scheme == "http" ? "ws" : "wss"
        return parts.url!
    }

    private func call(_ method: String, _ path: String, json: [String: Any],
                      timeout: TimeInterval = 15) async throws -> Data {
        try await call(method, path, body: try JSONSerialization.data(withJSONObject: json), timeout: timeout)
    }

    private func call(_ method: String, _ path: String, body: Data? = nil, query: [URLQueryItem] = [],
                      contentType: String = "application/json", timeout: TimeInterval = 15) async throws -> Data {
        var url = baseURL.appending(path: path)
        if !query.isEmpty {
            url.append(queryItems: query)
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.httpBody = body
        request.timeoutInterval = timeout
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue(contentType, forHTTPHeaderField: "Content-Type")

        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        switch status {
        case 200..<300:
            return data
        case 401:
            throw Problem.wrongToken
        default:
            let message = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["error"] as? String
            throw Problem.server(status, message ?? "Unexpected response.")
        }
    }

    static func describe(_ error: Error) -> String {
        if let problem = error as? Problem {
            return problem.localizedDescription
        }
        if let urlError = error as? URLError {
            if urlError.code == .appTransportSecurityRequiresSecureConnection {
                return Problem.insecureAddress.localizedDescription
            }
            return Problem.unreachable(urlError.localizedDescription).localizedDescription
        }
        return error.localizedDescription
    }
}

/// Whether a ping came back, set from URLSession's own queue.
private nonisolated final class PingAnswer: @unchecked Sendable {
    private let lock = NSLock()
    private var answer: Bool?

    var value: Bool? { lock.withLock { answer } }
    func set(_ alive: Bool) { lock.withLock { answer = alive } }
}
