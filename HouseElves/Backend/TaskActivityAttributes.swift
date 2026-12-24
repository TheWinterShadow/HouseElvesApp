// Live Activities are iPhone and iPad only; the Mac app leaves them out.
#if !targetEnvironment(macCatalyst)
import ActivityKit
import Foundation

/// Shared between the app and the widget extension (add this file to both targets).
/// One Live Activity shows the task that is running now and what its agent is doing.
nonisolated struct TaskActivityAttributes: ActivityAttributes {
    nonisolated struct ContentState: Codable, Hashable, Sendable {
        enum Phase: String, Codable, Hashable, Sendable {
            case running, waitingApproval, done, cancelled
        }

        var agentName: String
        var agentSymbol: String
        /// Index into the shared color palette, so the widget matches the agent's tint.
        var paletteIndex: Int
        var statusLine: String
        var phase: Phase
        var stepCount: Int
    }

    var taskID: UUID
    var taskTitle: String
    var startedAt: Date
}
#endif
