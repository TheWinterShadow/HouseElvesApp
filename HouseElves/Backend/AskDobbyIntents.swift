import AppIntents
import Foundation

/// "Hey Siri, ask House Elves…" and the same in Shortcuts: the question goes to Dobby's main
/// chat without opening the app, and his answer comes back as a notification.
struct AskDobbyIntent: AppIntent {
    static let title: LocalizedStringResource = "Ask Dobby"
    static let description = IntentDescription("Send a question or a request to Dobby. His answer arrives as a notification.")

    @Parameter(title: "Question", requestValueDialog: "What should I ask?")
    var question: String

    static var parameterSummary: some ParameterSummary {
        Summary("Ask Dobby \(\.$question)")
    }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let name = try await QuickAsk.send(question)
        return .result(dialog: "Sent. \(name) will answer in House Elves.")
    }
}

/// Opens Dobby's latest chat with the keyboard up, like the widget does.
struct OpenDobbyIntent: AppIntent {
    static let title: LocalizedStringResource = "Open Dobby"
    static let openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult & OpensIntent {
        .result(opensIntent: OpenURLIntent(URL(string: "houseelves://ask")!))
    }
}

struct HouseElvesShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: AskDobbyIntent(),
            phrases: ["Ask \(.applicationName)", "Ask Dobby in \(.applicationName)", "Tell \(.applicationName)"],
            shortTitle: "Ask Dobby",
            systemImageName: "wand.and.stars"
        )
        AppShortcut(
            intent: OpenDobbyIntent(),
            phrases: ["Open Dobby in \(.applicationName)", "Chat with Dobby in \(.applicationName)"],
            shortTitle: "Open Dobby",
            systemImageName: "bubble.left.and.text.bubble.right"
        )
    }
}

/// Sends a message to the orchestrator's main chat straight over HTTPS, for Siri and
/// Shortcuts, where the app's live connection isn't running.
enum QuickAsk {
    struct Failure: LocalizedError {
        let errorDescription: String?
    }

    /// Returns the orchestrator's name.
    static func send(_ text: String) async throws -> String {
        guard let url = BackendConfiguration.serverURL, let token = BackendConfiguration.token else {
            throw Failure(errorDescription: "Set up your server in House Elves first.")
        }
        var lookup = URLRequest(url: url.appending(path: "agents"))
        lookup.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (data, _) = try await URLSession.shared.data(for: lookup)
        let agents = (try JSONSerialization.jsonObject(with: data) as? [[String: Any]]) ?? []
        guard let dobby = agents.first(where: { (($0["role"] as? [String: Any])?["id"] as? String) == "orchestrator" }),
              let id = dobby["id"] as? String else {
            throw Failure(errorDescription: "Couldn't reach your server.")
        }
        var post = URLRequest(url: url.appending(path: "threads/\(id)/messages"))
        post.httpMethod = "POST"
        post.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        post.setValue("application/json", forHTTPHeaderField: "Content-Type")
        post.httpBody = try JSONSerialization.data(withJSONObject: [
            "text": text, "timeZone": TimeZone.current.identifier, "locale": Locale.current.identifier,
        ])
        let (_, response) = try await URLSession.shared.data(for: post)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw Failure(errorDescription: "Your server didn't take the message.")
        }
        return ((dobby["persona"] as? [String: Any])?["name"] as? String) ?? "Dobby"
    }
}
