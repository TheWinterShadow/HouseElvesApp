// Live Activities are iPhone and iPad only; the Mac app leaves them out.
#if !targetEnvironment(macCatalyst)
import ActivityKit
import Foundation

/// Keeps one Live Activity in sync with the most recent active task:
/// started when a task begins, updated as its status line changes,
/// ended (and left briefly on the lock screen) when it finishes.
@MainActor
final class LiveActivityManager {
    static let shared = LiveActivityManager()

    private var activity: Activity<TaskActivityAttributes>?

    private var enabled: Bool {
        ActivityAuthorizationInfo().areActivitiesEnabled
    }

    func update(task: AgentTask, agent: Agent?) {
        guard enabled else { return }
        let state = TaskActivityAttributes.ContentState(
            agentName: agent?.persona.name ?? "Agent",
            agentSymbol: agent?.persona.avatarSymbol ?? "sparkles",
            paletteIndex: agent?.role.paletteIndex ?? 0,
            statusLine: statusLine(for: task, agent: agent),
            phase: phase(for: task.state),
            stepCount: task.log.count
        )
        let content = ActivityContent(state: state, staleDate: nil)

        switch task.state {
        case .running, .waitingApproval:
            if let activity, activity.attributes.taskID == task.id {
                // The activity object can't be handed to another task safely; its id can.
                let id = activity.id
                Task {
                    for running in Activity<TaskActivityAttributes>.activities where running.id == id {
                        await running.update(content)
                    }
                }
            } else {
                // A newer task takes over the single activity slot.
                end(activity, final: nil)
                start(task: task, content: content)
            }
        case .done, .cancelled:
            guard let activity, activity.attributes.taskID == task.id else { return }
            end(activity, final: content)
            self.activity = nil
        }
    }

    /// The agent's live status changed without a task event (e.g. "running the test suite").
    func refresh(agent: Agent, task: AgentTask?) {
        guard let task, let activity, activity.attributes.taskID == task.id else { return }
        update(task: task, agent: agent)
    }

    private func start(task: AgentTask, content: ActivityContent<TaskActivityAttributes.ContentState>) {
        let attributes = TaskActivityAttributes(taskID: task.id, taskTitle: task.title, startedAt: task.startedAt)
        activity = try? Activity.request(attributes: attributes, content: content, pushType: nil)
    }

    private func end(_ activity: Activity<TaskActivityAttributes>?,
                     final content: ActivityContent<TaskActivityAttributes.ContentState>?) {
        guard let id = activity?.id else { return }
        Task {
            for running in Activity<TaskActivityAttributes>.activities where running.id == id {
                await running.end(content, dismissalPolicy: .after(.now.addingTimeInterval(60)))
            }
        }
    }

    private func statusLine(for task: AgentTask, agent: Agent?) -> String {
        switch task.state {
        case .waitingApproval: "Waiting for your approval"
        case .done: "Done"
        case .cancelled: "Cancelled"
        case .running:
            if agent?.status == .working, let line = agent?.statusLine {
                line.prefix(1).uppercased() + line.dropFirst()
            } else {
                "Working"
            }
        }
    }

    private func phase(for state: TaskState) -> TaskActivityAttributes.ContentState.Phase {
        switch state {
        case .running: .running
        case .waitingApproval: .waitingApproval
        case .done: .done
        case .cancelled: .cancelled
        }
    }
}
#else
import Foundation

/// The Mac has no Live Activities, so the store's calls here do nothing.
final class LiveActivityManager {
    static let shared = LiveActivityManager()
    func update(task: AgentTask, agent: Agent?) {}
    func refresh(agent: Agent, task: AgentTask?) {}
}
#endif