import SwiftUI
import UIKit

enum AppTab: Hashable, CaseIterable {
    case home, tasks, agents

    var title: String {
        switch self {
        case .home: "Home"
        case .tasks: "Tasks"
        case .agents: "Settings"
        }
    }

    var symbol: String {
        switch self {
        case .home: "house.fill"
        case .tasks: "checklist"
        case .agents: "gearshape.fill"
        }
    }
}

/// The three sections live side by side, and you switch between them from the top-right
/// corner of each section. There's no floating tab bar, so nothing covers the content or
/// sticks out over the keyboard, on any iPhone, Duo included. Chats open from Home: tap an elf.
struct ContentView: View {
    @Environment(AppStore.self) private var store
    @State private var selectedTab: AppTab = .home

    var body: some View {
        sections
        .environment(\.appTab, $selectedTab)
        .overlay { CelebrationView(trigger: store.celebrations).ignoresSafeArea() }
        .alert("Something went wrong", isPresented: problemIsShowing) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(store.problem ?? "")
        }
        .onChange(of: store.openThreadRequest) { _, threadID in
            // Every chat opens from Home, which picks the request up and clears it.
            if threadID != nil { selectedTab = .home }
        }
    }

    @ViewBuilder private var sections: some View {
        #if targetEnvironment(macCatalyst)
        // On a Mac, every section's top bar goes into the window's one title bar, so the hidden
        // sections took it over: the window said "Settings" on Home and a chat's buttons went
        // missing. There, only the section on screen exists.
        switch selectedTab {
        case .home: HomeView()
        case .tasks: TasksView()
        case .agents: AgentsView()
        }
        #else
        ZStack {
            tab(.home) { HomeView() }
            tab(.tasks) { TasksView() }
            tab(.agents) { AgentsView() }
        }
        #endif
    }

    private var problemIsShowing: Binding<Bool> {
        Binding(get: { store.problem != nil }, set: { if !$0 { store.problem = nil } })
    }

    /// Every section stays alive (keeps its scroll position and navigation); only the selected one shows.
    ///
    /// Switching is a quick fade and nothing else. It used to scale the whole screen and animate
    /// everything inside it too, which made each section's top bar jump; and the hidden sections
    /// kept their moving backgrounds and floating elves running, three screens' worth of animation
    /// at once, which is what made switching stutter. Hidden sections now hold still.
    private func tab<Content: View>(_ tab: AppTab, @ViewBuilder content: () -> Content) -> some View {
        let selected = selectedTab == tab
        return content()
            .environment(\.frozenTime, !selected)
            .animation(.easeOut(duration: 0.15)) { $0.opacity(selected ? 1 : 0) }
            .allowsHitTesting(selected)
            .accessibilityHidden(!selected)
    }
}

extension EnvironmentValues {
    /// The section on screen, so any section's top bar can switch to another.
    @Entry var appTab: Binding<AppTab> = .constant(.home)
}

/// Home, Tasks and Settings as one compact group of buttons in the top bar.
struct SectionSwitcher: View {
    @Environment(\.appTab) private var selection
    @Environment(AppStore.self) private var store

    var body: some View {
        HStack(spacing: 2) {
            ForEach(AppTab.allCases, id: \.self) { tab in
                let selected = selection.wrappedValue == tab
                Button {
                    selection.wrappedValue = tab
                } label: {
                    Image(systemName: tab.symbol)
                        .font(.system(size: 15, weight: .semibold))
                        .symbolEffect(.bounce, value: selected)
                        .frame(width: 34, height: 30)
                        .foregroundStyle(selected ? Color.accentColor : Color.primary.opacity(0.7))
                        .background {
                            if selected {
                                Capsule().fill(Color.accentColor.opacity(0.15))
                            }
                        }
                        .overlay(alignment: .topTrailing) {
                            if tab == .tasks, !store.approvals.isEmpty {
                                Circle().fill(.red).frame(width: 8, height: 8).offset(x: -3, y: 2)
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(tab.title)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .animation(.snappy(duration: 0.2), value: selection.wrappedValue)
    }
}

extension View {
    /// Puts the section buttons at the top right of this screen, the same spot in every section.
    func sectionSwitcher() -> some View {
        toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                SectionSwitcher()
            }
        }
    }
}

#Preview {
    let store = AppStore()
    ContentView()
        .environment(store)
        .task { await store.start() }
}
