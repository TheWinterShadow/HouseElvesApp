// Live Activities are iPhone and iPad only; the Mac app leaves them out.
#if !targetEnvironment(macCatalyst)
import ActivityKit
import SwiftUI
import WidgetKit

/// Lock screen and Dynamic Island views for the running task.
struct HouseElvesLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: TaskActivityAttributes.self) { context in
            LockScreenTaskView(context: context)
                .padding()
                .activityBackgroundTint(Color(.systemBackground).opacity(0.6))
        } dynamicIsland: { context in
            let tint = TaskPalette.color(context.state.paletteIndex)
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    AgentBadge(state: context.state, size: 40)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    PhaseLabel(phase: context.state.phase, startedAt: context.attributes.startedAt)
                        .font(.caption)
                }
                DynamicIslandExpandedRegion(.center) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(context.state.agentName).font(.headline)
                        Text(context.attributes.taskTitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    Text(context.state.statusLine)
                        .font(.subheadline)
                        .italic()
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            } compactLeading: {
                Image(systemName: context.state.agentSymbol)
                    .foregroundStyle(tint)
            } compactTrailing: {
                PhaseIcon(phase: context.state.phase)
            } minimal: {
                Image(systemName: context.state.agentSymbol)
                    .foregroundStyle(tint)
            }
            .keylineTint(tint)
        }
    }
}

private struct LockScreenTaskView: View {
    let context: ActivityViewContext<TaskActivityAttributes>

    var body: some View {
        HStack(spacing: 14) {
            AgentBadge(state: context.state, size: 48)
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(context.state.agentName).font(.headline)
                    Spacer()
                    PhaseLabel(phase: context.state.phase, startedAt: context.attributes.startedAt)
                        .font(.caption)
                }
                Text(context.attributes.taskTitle)
                    .font(.subheadline)
                    .lineLimit(1)
                Text(context.state.statusLine)
                    .font(.caption)
                    .italic()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }
}

private struct AgentBadge: View {
    let state: TaskActivityAttributes.ContentState
    let size: CGFloat

    var body: some View {
        ZStack {
            Circle().fill(TaskPalette.color(state.paletteIndex).gradient)
            Image(systemName: state.agentSymbol)
                .font(.system(size: size * 0.42, weight: .semibold))
                .foregroundStyle(.white)
        }
        .frame(width: size, height: size)
        .overlay {
            Circle()
                .strokeBorder(PhaseIcon.color(state.phase), lineWidth: 2.5)
                .padding(-4)
        }
        .padding(4)
    }
}

private struct PhaseLabel: View {
    let phase: TaskActivityAttributes.ContentState.Phase
    let startedAt: Date

    var body: some View {
        switch phase {
        case .running:
            Text(startedAt, style: .timer)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.trailing)
                .frame(maxWidth: 56, alignment: .trailing)
        case .waitingApproval:
            Label("Approval", systemImage: "hand.raised.fill").foregroundStyle(.orange)
        case .done:
            Label("Done", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
        case .cancelled:
            Label("Cancelled", systemImage: "xmark.circle.fill").foregroundStyle(.secondary)
        }
    }
}

private struct PhaseIcon: View {
    let phase: TaskActivityAttributes.ContentState.Phase

    static func color(_ phase: TaskActivityAttributes.ContentState.Phase) -> Color {
        switch phase {
        case .running: .blue
        case .waitingApproval: .orange
        case .done: .green
        case .cancelled: .gray
        }
    }

    var body: some View {
        switch phase {
        case .running: Image(systemName: "ellipsis").foregroundStyle(.blue)
        case .waitingApproval: Image(systemName: "hand.raised.fill").foregroundStyle(.orange)
        case .done: Image(systemName: "checkmark").foregroundStyle(.green)
        case .cancelled: Image(systemName: "xmark").foregroundStyle(.gray)
        }
    }
}

/// Same order as the app's AgentRole palette.
enum TaskPalette {
    static let colors: [Color] = [
        .purple, .teal, .orange, .indigo, .pink, .blue, .cyan, .green, .mint, .brown, .red, .yellow,
    ]

    static func color(_ index: Int) -> Color { colors[index % colors.count] }
}
#endif
