import SwiftUI

/// The task board: approvals first, then active jobs, then finished ones.
struct TasksView: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        let active = store.tasks.filter { $0.state == .running || $0.state == .waitingApproval }
        let finished = store.tasks.filter { $0.state == .done || $0.state == .cancelled }

        NavigationStack {
            List {
                if !store.approvals.isEmpty {
                    Section("Needs your approval") {
                        ForEach(store.approvals) { approval in
                            ApprovalCard(approval: approval)
                                .listRowInsets(EdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 0))
                                .listRowBackground(Color.clear)
                        }
                    }
                }
                if !active.isEmpty {
                    Section("Active") {
                        ForEach(active) { task in
                            NavigationLink(value: task.id) { TaskRow(task: task) }
                                .listRowBackground(TaskCardBackground())
                        }
                    }
                }
                if !finished.isEmpty {
                    Section("Finished") {
                        ForEach(finished) { task in
                            NavigationLink(value: task.id) { TaskRow(task: task) }
                                .listRowBackground(TaskCardBackground())
                        }
                    }
                }
            }
            .overlay {
                if store.tasks.isEmpty && store.approvals.isEmpty {
                    ContentUnavailableView("No tasks yet", systemImage: "checklist",
                                           description: Text("Ask an elf to do something."))
                }
            }
            .listRowSpacing(8)
            .themedBackground()
            .navigationTitle("Tasks")
            .sectionSwitcher()
            .navigationDestination(for: UUID.self) { id in
                TaskDetailView(taskID: id)
            }
        }
    }
}

/// Each task as its own rounded card, like the rest of the app.
struct TaskCardBackground: View {
    @Environment(\.theme) private var theme

    var body: some View {
        RoundedRectangle(cornerRadius: 18)
            .fill(theme.agentBubble.map { AnyShapeStyle($0) }
                  ?? AnyShapeStyle(theme.isClassic ? AnyShapeStyle(Color(.secondarySystemGroupedBackground))
                                                    : AnyShapeStyle(.regularMaterial)))
            .overlay {
                if let border = theme.agentBorder {
                    RoundedRectangle(cornerRadius: 18).strokeBorder(border, lineWidth: 1)
                }
            }
    }
}

struct TaskRow: View {
    @Environment(AppStore.self) private var store
    let task: AgentTask

    var body: some View {
        HStack(spacing: 12) {
            if let agent = store.agent(task.agentID) {
                AvatarView(agent: agent, size: 34)
                    .padding(4)
            }
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    if store.isHelperTask(task) {
                        Text("Helper")
                            .font(.caption2.weight(.bold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.accentColor.opacity(0.15), in: .capsule)
                            .foregroundStyle(Color.accentColor)
                    }
                    Text(task.title)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                }
                Text(subtitle)
                    .font(.caption)
                    .italic()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            StatePill(state: task.state)
        }
    }

    private var subtitle: String {
        let agent = store.agent(task.agentID)
        if task.state == .running, let line = agent?.statusLine {
            return line
        }
        return task.log.last?.text ?? agent?.persona.name ?? ""
    }
}

struct StatePill: View {
    let state: TaskState

    var body: some View {
        Text(state.title)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(state.color.opacity(0.15), in: .capsule)
            .foregroundStyle(state.color)
    }
}

/// The expanded view behind a status line: every thought, tool call and result.
struct TaskDetailView: View {
    @Environment(AppStore.self) private var store
    let taskID: UUID

    var body: some View {
        if let task = store.task(taskID) {
            List {
                Section {
                    HStack(spacing: 12) {
                        if let agent = store.agent(task.agentID) {
                            AvatarView(agent: agent, size: 44)
                                .padding(4)
                        }
                        VStack(alignment: .leading, spacing: 3) {
                            Text(task.title).font(.headline)
                            if let agent = store.agent(task.agentID) {
                                Text("\(agent.persona.name) · \(agent.role.title)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        StatePill(state: task.state)
                    }
                    LabeledContent("Started", value: task.startedAt.formatted(date: .omitted, time: .shortened))
                }
                if let approval = store.approval(for: taskID) {
                    Section {
                        ApprovalCard(approval: approval)
                            .listRowInsets(EdgeInsets())
                            .listRowBackground(Color.clear)
                    }
                }
                Section("Log") {
                    ForEach(task.log) { entry in
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Image(systemName: entry.kind.symbol)
                                .foregroundStyle(.secondary)
                                .frame(width: 20)
                            VStack(alignment: .leading, spacing: 2) {
                                Group {
                                    if entry.kind == .result {
                                        MarkdownText(text: entry.text)
                                    } else {
                                        Text(entry.text)
                                            .font(entry.kind == .toolCall ? .footnote.monospaced() : .footnote)
                                    }
                                }
                                .font(.footnote)
                                Text(entry.date, style: .time)
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                            }
                        }
                    }
                }
            }
            .themedBackground()
            .navigationTitle("Task")
            .navigationBarTitleDisplayMode(.inline)
        } else {
            ContentUnavailableView("Task not found", systemImage: "questionmark.circle")
        }
    }
}
