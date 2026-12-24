import SwiftUI

extension AgentRole {
    /// The elf's color, from the current theme's palette.
    var tint: Color {
        let palette = Theme.current.palette
        return palette[paletteIndex % palette.count]
    }
}

extension TaskState {
    var color: Color {
        switch self {
        case .running: .blue
        case .waitingApproval: .orange
        case .done: .green
        case .cancelled: .gray
        }
    }
}

extension RiskTier {
    var color: Color {
        switch self {
        case .read, .lowWrite: .secondary
        case .risky: .orange
        case .dangerous: .red
        }
    }
}

extension LogEntry.Kind {
    var symbol: String {
        switch self {
        case .thought: "brain"
        case .toolCall: "wrench.and.screwdriver"
        case .result: "checkmark.circle"
        case .approval: "hand.raised"
        }
    }
}

/// Light, dark, or follow the system. Stored per device.
enum AppearanceSetting: String, CaseIterable, Identifiable {
    case system, light, dark

    static let storageKey = "appearance"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: "System"
        case .light: "Light"
        case .dark: "Dark"
        }
    }

    var colorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
}
