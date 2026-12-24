import SwiftUI

/// The looks you can switch between in Settings. Each one sets the colors, type, background,
/// chat bubbles, elf colors and the little celebration when you approve something.
enum ThemeKind: String, CaseIterable, Identifiable, Sendable {
    case classic, storybook, bubbly, nightSky, glass

    static let storageKey = "theme"
    var id: String { rawValue }
    var theme: Theme { Theme.all[self]! }
}

struct Theme: Sendable {
    enum Decoration: Sendable { case none, storybook, bubbles, stars, glass }
    enum Celebration: Sendable { case none, sparkles, confetti, fireflies, ripples }

    let kind: ThemeKind
    let title: String
    let summary: String
    /// nil follows the Light/Dark/System setting.
    let colorScheme: ColorScheme?
    let fontDesign: Font.Design
    let titleDesign: Font.Design
    let accent: Color
    let background: [Color]
    let userBubble: [Color]
    let userText: Color
    /// nil uses the system's frosted material.
    let agentBubble: Color?
    let agentBorder: Color?
    /// Colors for the elves, by their palette index.
    let palette: [Color]
    let decoration: Decoration
    let celebration: Celebration
    let bubbleRadius: CGFloat

    var isClassic: Bool { kind == .classic }

    /// The theme in use. Read by places with no view environment, like an agent's color.
    nonisolated(unsafe) static var current: Theme = all[.classic]!

    nonisolated static let all: [ThemeKind: Theme] = [
        .classic: Theme(
            kind: .classic, title: "Classic", summary: "The original look. Follows light and dark mode.",
            colorScheme: nil, fontDesign: .default, titleDesign: .default, accent: .accentColor,
            background: [], userBubble: [.accentColor], userText: .white, agentBubble: nil, agentBorder: nil,
            palette: [.purple, .teal, .orange, .indigo, .pink, .blue, .cyan, .green, .mint, .brown, .red, .yellow],
            decoration: .none, celebration: .sparkles, bubbleRadius: 18),
        .storybook: Theme(
            kind: .storybook, title: "Cozy Storybook", summary: "Parchment, ink and gold, with golden sparkles.",
            colorScheme: .light, fontDesign: .rounded, titleDesign: .serif, accent: Color(hex: 0x9A6A12),
            background: [Color(hex: 0xFFF8E8), Color(hex: 0xF3E6C8)],
            userBubble: [Color(hex: 0x6E9E58), Color(hex: 0x5E8C4A)], userText: Color(hex: 0xFFFDF4),
            agentBubble: Color(hex: 0xFFFAF0), agentBorder: Color(hex: 0xE7D7B6),
            palette: [0xD9A441, 0xC45B4A, 0x5E8C4A, 0x9B6FB0, 0xE08A3C, 0x7FA7C9, 0xB07D4F, 0x4F8C83].map { Color(hex: $0) },
            decoration: .storybook, celebration: .sparkles, bubbleRadius: 18),
        .bubbly: Theme(
            kind: .bubbly, title: "Bright & Bubbly", summary: "Candy colors, bouncy and fun, with confetti.",
            colorScheme: .light, fontDesign: .rounded, titleDesign: .rounded, accent: Color(hex: 0x8B5CF6),
            background: [Color(hex: 0xFFF0F7), Color(hex: 0xEEF6FF), Color(hex: 0xF2FFF8)],
            userBubble: [Color(hex: 0x8B5CF6), Color(hex: 0xFF5FA2)], userText: .white,
            agentBubble: .white, agentBorder: nil,
            palette: [0x8B5CF6, 0xFF5FA2, 0x3DDC97, 0x4DA3FF, 0xFF9F43, 0xFFC93D, 0x00C2C7, 0xFF6B6B].map { Color(hex: $0) },
            decoration: .bubbles, celebration: .confetti, bubbleRadius: 22),
        .nightSky: Theme(
            kind: .nightSky, title: "Magical Night Sky", summary: "Stars, a moon, fireflies and lantern-lit elves.",
            colorScheme: .dark, fontDesign: .rounded, titleDesign: .serif, accent: Color(hex: 0xFFC56B),
            background: [Color(hex: 0x0B1230), Color(hex: 0x16215A), Color(hex: 0x2A2370)],
            userBubble: [Color(hex: 0x3B4BB8), Color(hex: 0x6B4BD1)], userText: .white,
            agentBubble: Color.white.opacity(0.08), agentBorder: Color.white.opacity(0.1),
            palette: [0xFFC56B, 0xFF8A6B, 0x6BE4FF, 0xC49BFF, 0xFFB86B, 0x8FB8FF, 0x7CF2B5, 0xFF9AD5].map { Color(hex: $0) },
            decoration: .stars, celebration: .fireflies, bubbleRadius: 18),
        .glass: Theme(
            kind: .glass, title: "Playful Glass", summary: "Frosted glass over a drifting pastel sky, with ripples.",
            colorScheme: .light, fontDesign: .default, titleDesign: .rounded, accent: Color(hex: 0x5B4BDB),
            background: [Color(hex: 0xFFD6C9), Color(hex: 0xD9C8FF), Color(hex: 0xC8F5E4), Color(hex: 0xC9E6FF)],
            userBubble: [Color(hex: 0x5B4BDB), Color(hex: 0x7A6BF0)], userText: .white,
            agentBubble: nil, agentBorder: Color.white.opacity(0.8),
            palette: [0x5B4BDB, 0xFF7A59, 0x18B98A, 0x3D8BFF, 0xF5A623, 0xB455E0, 0x00A6A6, 0xE5484D].map { Color(hex: $0) },
            decoration: .glass, celebration: .ripples, bubbleRadius: 20),
    ]
}

extension Color {
    nonisolated init(hex: UInt32) {
        self.init(red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255)
    }
}

extension EnvironmentValues {
    @Entry var theme: Theme = Theme.all[.classic]!
}

// MARK: - Backgrounds

extension View {
    /// The theme's background behind this screen. Classic keeps the system's own.
    func themedBackground() -> some View {
        modifier(ThemedBackground())
    }
}

private struct ThemedBackground: ViewModifier {
    @Environment(\.theme) private var theme

    func body(content: Content) -> some View {
        if theme.isClassic {
            content
        } else {
            content
                .scrollContentBackground(.hidden)
                .background { ThemeBackground().ignoresSafeArea() }
        }
    }
}

struct ThemeBackground: View {
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            LinearGradient(colors: theme.background, startPoint: .top, endPoint: .bottom)
            switch theme.decoration {
            case .none: EmptyView()
            case .storybook: storybook
            case .bubbles: moving(BubblesLayer())
            case .stars: moving(StarsLayer())
            case .glass: moving(GlassLayer(colors: theme.background))
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    @ViewBuilder private func moving<Layer: View>(_ layer: Layer) -> some View {
        if reduceMotion {
            layer.environment(\.frozenTime, true)
        } else {
            layer
        }
    }

    private var storybook: some View {
        GeometryReader { geo in
            Circle().fill(Color(hex: 0xD9A441).opacity(0.16)).frame(width: 160)
                .position(x: geo.size.width * 0.15, y: geo.size.height * 0.12)
            Circle().fill(Color(hex: 0x5E8C4A).opacity(0.13)).frame(width: 240)
                .position(x: geo.size.width * 0.9, y: geo.size.height * 0.85)
            Circle().fill(Color(hex: 0xC45B4A).opacity(0.07)).frame(width: 120)
                .position(x: geo.size.width * 0.85, y: geo.size.height * 0.3)
        }
    }
}

extension EnvironmentValues {
    /// Set under Reduce Motion: decorations hold still.
    @Entry var frozenTime: Bool = false
}

/// Soft candy-colored bubbles drifting upward.
private struct BubblesLayer: View {
    @Environment(\.frozenTime) private var frozen
    private let colors: [Color] = [0xFFD93D, 0x3DDC97, 0xFF5FA2, 0x4DA3FF, 0x8B5CF6].map { Color(hex: $0) }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 20, paused: frozen)) { context in
            let time = context.date.timeIntervalSinceReferenceDate
            Canvas { canvas, size in
                for index in 0..<10 {
                    let seed = Double(index) * 1.618
                    let radius = 14 + 26 * (seed.truncatingRemainder(dividingBy: 1))
                    let x = size.width * ((seed * 0.37).truncatingRemainder(dividingBy: 1)) + sin(time * 0.3 + seed) * 18
                    let travel = (time * (6 + Double(index)) + seed * 200).truncatingRemainder(dividingBy: size.height + 80)
                    let y = size.height + 40 - travel
                    let rect = CGRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2)
                    canvas.fill(Path(ellipseIn: rect), with: .color(colors[index % colors.count].opacity(0.22)))
                }
            }
        }
    }
}

/// Twinkling stars, a crescent moon and a few drifting fireflies.
private struct StarsLayer: View {
    @Environment(\.frozenTime) private var frozen

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 24, paused: frozen)) { context in
            let time = context.date.timeIntervalSinceReferenceDate
            Canvas { canvas, size in
                for index in 0..<70 {
                    let a = Double(index) * 12.9898, b = Double(index) * 78.233
                    let x = (sin(a) * 43758.5453).truncatingRemainder(dividingBy: 1).magnitude * size.width
                    let y = (sin(b) * 12345.6789).truncatingRemainder(dividingBy: 1).magnitude * size.height
                    let twinkle = 0.35 + 0.65 * (0.5 + 0.5 * sin(time * (0.8 + Double(index % 5) * 0.3) + a))
                    let star = index % 9 == 0 ? 2.2 : 1.3
                    canvas.fill(Path(ellipseIn: CGRect(x: x, y: y, width: star, height: star)),
                                with: .color(.white.opacity(twinkle)))
                }
                // The moon: a pale disc with a bite taken out.
                // Upper middle: clear of the top bar's buttons and of the clock and camera
                // (which sit in the Duo's right-hand column).
                let moon = CGRect(x: size.width * 0.58, y: 110, width: 42, height: 42)
                canvas.drawLayer { layer in
                    layer.addFilter(.shadow(color: Color(hex: 0xF6E7B8).opacity(0.7), radius: 12))
                    layer.fill(Path(ellipseIn: moon), with: .color(Color(hex: 0xF6E7B8)))
                    layer.blendMode = .destinationOut
                    layer.fill(Path(ellipseIn: moon.offsetBy(dx: 12, dy: -8)), with: .color(.black))
                }
                for index in 0..<6 {
                    let seed = Double(index) * 2.3
                    let x = size.width * (0.15 + 0.7 * (0.5 + 0.5 * sin(time * 0.07 + seed)))
                    let y = size.height * (0.4 + 0.5 * (0.5 + 0.5 * cos(time * 0.05 + seed * 1.7)))
                    let glow = 0.3 + 0.7 * (0.5 + 0.5 * sin(time * 1.4 + seed))
                    canvas.drawLayer { layer in
                        layer.addFilter(.blur(radius: 4))
                        layer.fill(Path(ellipseIn: CGRect(x: x - 5, y: y - 5, width: 10, height: 10)),
                                   with: .color(Color(hex: 0xFFD678).opacity(glow * 0.8)))
                    }
                    canvas.fill(Path(ellipseIn: CGRect(x: x - 2, y: y - 2, width: 4, height: 4)),
                                with: .color(Color(hex: 0xFFF2C4).opacity(glow)))
                }
            }
        }
    }
}

/// A pastel mesh that slowly shifts, for the frosted glass to sit on.
private struct GlassLayer: View {
    let colors: [Color]
    @Environment(\.frozenTime) private var frozen

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 20, paused: frozen)) { context in
            let t = Float(context.date.timeIntervalSinceReferenceDate)
            let wobble = { (phase: Float) in 0.5 + 0.18 * sin(t * 0.25 + phase) }
            MeshGradient(
                width: 3, height: 3,
                points: [
                    [0, 0], [wobble(0), 0], [1, 0],
                    [0, wobble(1.3)], [wobble(2.1), wobble(0.7)], [1, wobble(2.8)],
                    [0, 1], [wobble(3.6), 1], [1, 1],
                ],
                colors: [
                    colors[0], colors[1], colors[3],
                    colors[1], colors[2], colors[0],
                    colors[3], colors[0], colors[2],
                ]
            )
        }
    }
}

// MARK: - Celebrations

/// A short burst over the whole screen when you approve something, in the theme's style.
struct CelebrationView: View {
    let trigger: Int
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var startedAt: Date?

    private let duration: TimeInterval = 2.2

    var body: some View {
        TimelineView(.animation(paused: startedAt == nil)) { context in
            Canvas { canvas, size in
                guard let startedAt else { return }
                let elapsed = context.date.timeIntervalSince(startedAt)
                guard elapsed < duration else { return }
                draw(in: &canvas, size: size, progress: elapsed / duration)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onChange(of: trigger) { _, _ in
            guard !reduceMotion, theme.celebration != .none else { return }
            startedAt = .now
            Task {
                try? await Task.sleep(for: .seconds(duration))
                startedAt = nil
            }
        }
    }

    private func draw(in canvas: inout GraphicsContext, size: CGSize, progress p: Double) {
        let center = CGPoint(x: size.width / 2, y: size.height * 0.55)
        let fade = 1 - p
        switch theme.celebration {
        case .none:
            return
        case .sparkles:
            for index in 0..<36 {
                let angle = Double(index) / 36 * .pi * 2 + Double(index % 3)
                let distance = (80 + Double(index % 7) * 22) * easeOut(p)
                let point = CGPoint(x: center.x + cos(angle) * distance, y: center.y + sin(angle) * distance + 60 * p * p)
                let text = Text(["✦", "✧", "⋆", "★"][index % 4]).font(.system(size: 12 + Double(index % 4) * 4))
                    .foregroundStyle(theme.palette[index % 3].opacity(fade))
                canvas.draw(text, at: point)
            }
        case .confetti:
            for index in 0..<70 {
                let spread = (Double(index % 14) / 13 - 0.5) * 2.2
                let speed = 280 + Double(index % 9) * 40
                let x = center.x + sin(spread) * speed * p
                let y = center.y - cos(spread) * speed * p + 520 * p * p
                var piece = canvas
                piece.translateBy(x: x, y: y)
                piece.rotate(by: .degrees(Double(index * 47) + p * 720))
                piece.fill(Path(roundedRect: CGRect(x: -4, y: -6, width: 8, height: 12), cornerRadius: index % 3 == 0 ? 4 : 1.5),
                           with: .color(theme.palette[index % theme.palette.count].opacity(min(1, fade * 1.6))))
            }
        case .fireflies:
            for index in 0..<30 {
                let angle = Double(index) * 2.399
                let distance = (60 + Double(index % 8) * 24) * easeOut(p)
                let point = CGPoint(x: center.x + cos(angle) * distance, y: center.y + sin(angle) * distance - 80 * p)
                let color = [Color(hex: 0xFFE9A8), Color(hex: 0x6BE4FF), Color(hex: 0xC49BFF)][index % 3]
                canvas.drawLayer { layer in
                    layer.addFilter(.blur(radius: 5))
                    layer.fill(Path(ellipseIn: CGRect(x: point.x - 7, y: point.y - 7, width: 14, height: 14)),
                               with: .color(color.opacity(fade)))
                }
                canvas.fill(Path(ellipseIn: CGRect(x: point.x - 2.5, y: point.y - 2.5, width: 5, height: 5)),
                            with: .color(.white.opacity(fade)))
            }
        case .ripples:
            for ring in 0..<4 {
                let local = max(0, min(1, (p - Double(ring) * 0.1) / 0.75))
                guard local > 0 else { continue }
                let radius = 40 + 260 * easeOut(local)
                let rect = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
                canvas.stroke(Path(ellipseIn: rect), with: .color(theme.accent.opacity((1 - local) * 0.6)), lineWidth: 2.5)
                canvas.fill(Path(ellipseIn: rect), with: .color(.white.opacity((1 - local) * 0.08)))
            }
        }
    }

    private func easeOut(_ x: Double) -> Double { 1 - pow(1 - x, 3) }
}

// MARK: - Picker

/// The theme cards in Settings.
struct ThemePicker: View {
    @Binding var selection: ThemeKind

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 12) {
                ForEach(ThemeKind.allCases) { kind in
                    let theme = kind.theme
                    let selected = kind == selection
                    Button {
                        withAnimation(.snappy) { selection = kind }
                    } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            ZStack {
                                RoundedRectangle(cornerRadius: 14)
                                    .fill(LinearGradient(colors: theme.background.isEmpty
                                                         ? [Color(.secondarySystemBackground), Color(.systemBackground)]
                                                         : theme.background,
                                                         startPoint: .topLeading, endPoint: .bottomTrailing))
                                HStack(spacing: -6) {
                                    ForEach(0..<4) { index in
                                        Circle().fill(theme.palette[index]).frame(width: 20, height: 20)
                                            .overlay(Circle().stroke(.white.opacity(0.8), lineWidth: 1.5))
                                    }
                                }
                            }
                            .frame(width: 120, height: 70)
                            .overlay(RoundedRectangle(cornerRadius: 14)
                                .strokeBorder(selected ? Color.accentColor : Color.primary.opacity(0.1),
                                              lineWidth: selected ? 3 : 1))
                            Text(theme.title).font(.caption.weight(.semibold)).lineLimit(1)
                            Text(theme.summary).font(.caption2).foregroundStyle(.secondary).lineLimit(2)
                                .frame(width: 120, alignment: .leading)
                        }
                        .scaleEffect(selected ? 1 : 0.96)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(theme.title) theme")
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            .padding(.vertical, 4)
        }
    }
}
