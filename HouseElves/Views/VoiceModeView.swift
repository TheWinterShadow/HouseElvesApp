import SwiftUI
import UIKit

/// Hands-free voice with an agent: talk, pause, hear the reply, talk again.
/// Talk over a reply to interrupt it; answer approvals with "yes" or "no".
struct VoiceModeView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    let agentID: UUID

    @State private var session = VoiceSession()
    @State private var pulsing = false

    var body: some View {
        let messages = store.messages(in: agentID)
        let approvals = store.approvals(in: agentID)

        ZStack {
            Color.black.ignoresSafeArea()

            VStack(spacing: 20) {
                Spacer(minLength: 24)

                if let agent = store.owner(of: agentID) {
                    AvatarView(agent: agent, size: 140)
                        .scaleEffect(pulsing ? 1.06 : 0.96)
                        .animation(isLive ? .easeInOut(duration: 0.9).repeatForever(autoreverses: true) : .default,
                                   value: pulsing)
                    Text(agent.persona.name)
                        .font(.title2.bold())
                        .foregroundStyle(.white)
                }

                Text(phaseLabel)
                    .font(.headline)
                    .italic()
                    .foregroundStyle(.white.opacity(0.7))
                    .contentTransition(.opacity)

                if case let .unavailable(reason) = session.phase {
                    Text(reason)
                        .font(.callout)
                        .foregroundStyle(.white.opacity(0.8))
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 32)
                    Button("Open Settings") {
                        if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                    }
                    .buttonStyle(.borderedProminent)
                } else {
                    VStack(spacing: 12) {
                        if !session.transcript.isEmpty {
                            Text(session.transcript)
                                .font(.title3)
                                .foregroundStyle(.white)
                        }
                        if !session.lastReply.isEmpty {
                            Text(session.lastReply)
                                .font(.callout)
                                .foregroundStyle(.white.opacity(0.6))
                        }
                    }
                    .multilineTextAlignment(.center)
                    .lineLimit(5)
                    .padding(.horizontal, 28)
                    .animation(.default, value: session.transcript)
                }

                ForEach(approvals) { approval in
                    ApprovalCard(approval: approval)
                        .padding(.horizontal)
                }

                Spacer(minLength: 24)

                if session.usingBasicVoice {
                    Text("For a natural voice, download one in Settings > Accessibility > Read & Speak > Voices > English (pick one marked Premium), or set up the server voice.")
                        .font(.caption)
                        .foregroundStyle(.yellow.opacity(0.8))
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 32)
                }

                Text("Just talk. Pause when you're done, and talk over a reply to interrupt.")
                    .font(.footnote)
                    .foregroundStyle(.white.opacity(0.5))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 32)

                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark")
                        .font(.title2.bold())
                        .frame(width: 64, height: 64)
                        .background(.red, in: .circle)
                        .foregroundStyle(.white)
                }
                .accessibilityLabel("End voice mode")
                .padding(.bottom, 12)
            }
        }
        // Dark on purpose, so cards and text read well on the black background.
        .environment(\.colorScheme, .dark)
        .task {
            pulsing = true
            await session.start(store: store, threadID: agentID)
        }
        .onDisappear { session.stop() }
        .onChange(of: messages.map(\.id)) { _, _ in session.receive(store.messages(in: agentID)) }
        .onChange(of: approvals.map(\.id)) { _, _ in session.announce(store.approvals(in: agentID)) }
    }

    private var isLive: Bool {
        session.phase == .listening || session.phase == .speaking
    }

    private var phaseLabel: String {
        switch session.phase {
        case .starting: "Starting"
        case .listening: "Listening"
        case .thinking: "Thinking"
        case .speaking: "Speaking"
        case .unavailable: "Voice is off"
        }
    }
}
