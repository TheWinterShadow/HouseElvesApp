import SwiftUI
import UIKit

/// A static avatar with status effects: a ring, a glow while working, and a badge.
struct AvatarView: View {
    let agent: Agent
    var size: CGFloat = 64

    @State private var glowing = false
    @State private var spinning = false

    private var isWorking: Bool { agent.status == .working }

    private var photo: UIImage? {
        agent.persona.avatarImageData.flatMap(UIImage.init(data:))
    }

    var body: some View {
        ZStack {
            Circle().fill(agent.role.tint.gradient)
            if let photo {
                Image(uiImage: photo)
                    .resizable()
                    .scaledToFill()
                    .frame(width: size, height: size)
                    .clipShape(Circle())
            } else {
                Image(systemName: agent.persona.avatarSymbol)
                    .font(.system(size: size * 0.42, weight: .semibold))
                    .foregroundStyle(.white)
            }
        }
        .frame(width: size, height: size)
        .overlay {
            Circle()
                .strokeBorder(ringColor, lineWidth: ringWidth)
                .padding(-(ringWidth + 3))
                .animation(.easeInOut(duration: 0.4), value: agent.status)
        }
        .overlay {
            // While working, a bright arc chases around the ring.
            if isWorking {
                Circle()
                    .trim(from: 0, to: 0.28)
                    .stroke(AngularGradient(colors: [agent.role.tint.opacity(0), .white.opacity(0.9)],
                                            center: .center, startAngle: .zero, endAngle: .degrees(100)),
                            style: StrokeStyle(lineWidth: ringWidth, lineCap: .round))
                    .padding(-(ringWidth / 2 + 3))
                    .rotationEffect(.degrees(spinning ? 360 : 0))
                    .onAppear {
                        withAnimation(.linear(duration: 1.4).repeatForever(autoreverses: false)) { spinning = true }
                    }
                    .onDisappear { spinning = false }
                    .transition(.opacity)
            }
        }
        .shadow(color: isWorking ? agent.role.tint.opacity(glowing ? 0.9 : 0.25) : .clear,
                radius: glowing ? size * 0.25 : size * 0.08)
        .overlay(alignment: .topTrailing) {
            badge
                .transition(.scale.combined(with: .opacity))
                .animation(.spring(duration: 0.35, bounce: 0.5), value: agent.status)
        }
        .task(id: isWorking) {
            guard isWorking else {
                withAnimation(.default) { glowing = false }
                return
            }
            withAnimation(.easeInOut(duration: 1.0).repeatForever(autoreverses: true)) {
                glowing = true
            }
        }
        .accessibilityElement()
        .accessibilityLabel("\(agent.persona.name), \(statusDescription)")
    }

    private var ringColor: Color {
        switch agent.status {
        case .idle: Color.secondary.opacity(0.3)
        case .working: agent.role.tint
        case .needsApproval: .orange
        case .hasResult: .green
        }
    }

    private var ringWidth: CGFloat {
        agent.status == .idle ? 1.5 : 3
    }

    private var statusDescription: String {
        switch agent.status {
        case .idle: "idle"
        case .working: agent.statusLine ?? "working"
        case .needsApproval: "needs your approval"
        case .hasResult: "has a result"
        }
    }

    @ViewBuilder private var badge: some View {
        switch agent.status {
        case .needsApproval:
            Image(systemName: "exclamationmark.circle.fill")
                .symbolRenderingMode(.palette)
                .foregroundStyle(.white, .orange)
                .font(.system(size: max(size * 0.3, 12)))
                .background(Circle().fill(.background))
        case .hasResult:
            Circle()
                .fill(.green)
                .frame(width: max(size * 0.22, 8), height: max(size * 0.22, 8))
                .overlay(Circle().stroke(.background, lineWidth: 2))
        case .idle, .working:
            EmptyView()
        }
    }
}
