import SwiftUI

/// A plan with its steps, status, and approve/reject buttons.
struct PlanView: View {
    @Environment(AppStore.self) private var store
    let plan: Plan

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // Header with status pill
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(plan.title)
                        .font(.headline)
                    if !plan.description.isEmpty {
                        Text(plan.description)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                StatusPill(status: plan.status)
            }

            // Steps
            VStack(alignment: .leading, spacing: 8) {
                ForEach(plan.steps.sorted(by: { $0.order < $1.order })) { step in
                    PlanStepRow(step: step)
                }
            }

            // Action buttons for pending approval
            if plan.status == .pendingApproval {
                HStack(spacing: 12) {
                    Button("Reject") {
                        store.approvePlan(plan.id, approved: false)
                    }
                    .buttonStyle(.bordered)
                    .tint(.red)

                    Button("Approve") {
                        store.approvePlan(plan.id, approved: true)
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
        }
        .padding()
        .background(
            RoundedRectangle(cornerRadius: 16)
                .fill(Color(.secondarySystemGroupedBackground))
        )
    }
}

/// A single step in a plan.
struct PlanStepRow: View {
    let step: PlanStep

    var body: some View {
        HStack(spacing: 10) {
            // Status icon
            Image(systemName: iconName)
                .foregroundStyle(step.status.tint)
                .font(.system(size: 16))

            VStack(alignment: .leading, spacing: 2) {
                Text(step.title)
                    .font(.subheadline.weight(.medium))
                if !step.description.isEmpty {
                    Text(step.description)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if let statusLine = step.statusLine {
                    Text(statusLine)
                        .font(.caption2)
                        .italic()
                        .foregroundStyle(.tertiary)
                }
            }

            Spacer()

            // Status pill
            Text(step.status.title)
                .font(.caption2.weight(.semibold))
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(step.status.tint.opacity(0.15), in: .capsule)
                .foregroundStyle(step.status.tint)
        }
        .padding(.vertical, 4)
    }

    private var iconName: String {
        switch step.status {
        case .pending: "circle"
        case .running: "arrow.clockwise.circle.fill"
        case .waitingApproval: "exclamationmark.circle.fill"
        case .completed: "checkmark.circle.fill"
        case .failed: "xmark.circle.fill"
        case .skipped: "minus.circle"
        }
    }
}

/// A colored pill showing a plan's status.
struct StatusPill: View {
    let status: PlanStatus

    var body: some View {
        Text(status.title)
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(status.tint.opacity(0.15), in: .capsule)
            .foregroundStyle(status.tint)
    }
}