import SwiftUI

/// Everything behind one message: each time the model thought, every tool it called with what
/// came back, hand-offs to teammates and their work, and approvals. Read back from the server's
/// action log when you open it; nothing extra is stored per message.
struct MessageTraceView: View {
    @Environment(AppStore.self) private var store
    let message: ChatMessage

    @State private var steps: [ActivityEntry] = []
    @State private var loaded = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            List {
                if !steps.isEmpty {
                    Section {
                        summary
                    }
                    Section("Step by step") {
                        ForEach(steps) { step in
                            NavigationLink {
                                ActivityDetailView(entry: step)
                            } label: {
                                StepRow(step: step, start: steps.first?.date ?? step.date)
                            }
                        }
                    }
                }
            }
            .overlay {
                if let error {
                    ContentUnavailableView("Couldn't load the steps", systemImage: "exclamationmark.triangle",
                                           description: Text(error))
                } else if !loaded {
                    ProgressView()
                } else if steps.isEmpty {
                    ContentUnavailableView("No steps recorded", systemImage: "point.3.connected.trianglepath.dotted",
                                           description: Text(store.isDemoMode
                                                             ? "Demo mode doesn't keep a log. Connect your server to see how replies are made."
                                                             : "This message is older than the action log, or nothing ran for it."))
                }
            }
            .themedBackground()
            .navigationTitle("How this was made")
            .navigationBarTitleDisplayMode(.inline)
            .task { await load() }
        }
    }

    private var summary: some View {
        let thinking = steps.filter { $0.kind == "model_call" }
        let tools = steps.filter { $0.kind == "tool_call" }
        let total = (steps.last?.date ?? .now).timeIntervalSince(steps.first?.date ?? .now)
        let checkedLive = !tools.isEmpty || steps.contains { $0.kind == "handoff_started" }
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 16) {
                stat("\(thinking.count)", "model calls")
                stat("\(tools.count)", "tool calls")
                stat(String(format: "%.1fs", total), "start to finish")
            }
            Label(checkedLive ? "Looked things up with tools" : "Answered from the model's own knowledge",
                  systemImage: checkedLive ? "checkmark.seal.fill" : "brain")
                .font(.footnote)
                .foregroundStyle(checkedLive ? .green : .secondary)
            if steps.contains(where: { $0.kind == "grounding_nudge" }) {
                Label("Was sent back once to look something up", systemImage: "arrow.uturn.backward")
                    .font(.footnote)
                    .foregroundStyle(.orange)
            }
        }
    }

    private func stat(_ value: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(value).font(.title3.bold().monospacedDigit())
            Text(label).font(.caption2).foregroundStyle(.secondary)
        }
    }

    private func load() async {
        do {
            steps = try await store.messageTrace(message)
            error = nil
        } catch {
            self.error = LiveBackend.describe(error)
        }
        loaded = true
    }
}

/// One step, with what kind of step it was and how long it took.
private struct StepRow: View {
    let step: ActivityEntry
    let start: Date

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol)
                .font(.subheadline)
                .foregroundStyle(step.isProblem ? Color.red : Color.accentColor)
                .frame(width: 22)
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(title).font(.subheadline.weight(.semibold))
                    Spacer()
                    Text("+" + String(format: "%.1fs", step.date.timeIntervalSince(start)))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.tertiary)
                }
                if let detail {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                }
            }
        }
    }

    private var symbol: String {
        switch step.kind {
        case "message_in": "person.fill"
        case "message_out": "text.bubble"
        case "model_call": "brain"
        case "tool_call": "wrench.and.screwdriver"
        case "handoff_started", "handoff_finished": "arrow.triangle.branch"
        case "approval_requested", "approval_answered": "hand.raised"
        case "grounding_nudge": "arrow.uturn.backward"
        case "file_shared": "paperclip"
        default: step.isProblem ? "exclamationmark.triangle" : "circle"
        }
    }

    private var title: String {
        let who = step.agent ?? ""
        switch step.kind {
        case "model_call":
            if let calls = step.field("tool_calls") { return "\(who) decided to use \(calls.cleanedList)" }
            return "\(who) wrote the reply"
        case "tool_call": return step.field("tool") ?? "Tool call"
        case "grounding_nudge": return "Sent back to look it up"
        case "answered_unchecked": return "Answered without checking"
        default: return step.title
        }
    }

    private var detail: String? {
        var parts: [String] = []
        if let time = step.duration { parts.append(time) }
        switch step.kind {
        case "model_call":
            if let read = step.field("prompt_tokens"), let wrote = step.field("reply_tokens") {
                parts.append("read \(read) tokens, wrote \(wrote)")
            }
        case "tool_call":
            if let arguments = step.field("arguments") { parts.append(arguments.cleanedList) }
            if step.field("approved") == "0" || step.field("approved") == "false" { parts.append("denied") }
        default:
            if !step.summary.isEmpty { parts.append(step.summary) }
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

private extension String {
    /// JSON-ish text like ["a", "b"] or {"q": "x"} as plain words for a row.
    var cleanedList: String {
        filter { !"[]{}\"\n".contains($0) }
            .split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: ", ")
    }
}
