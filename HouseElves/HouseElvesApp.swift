import SwiftUI

@main struct HouseElvesApp: App {
    @State private var store = AppStore()
    @UIApplicationDelegateAdaptor(PushRegistration.self) private var pushRegistration
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(AppearanceSetting.storageKey) private var appearance: AppearanceSetting = .system
    @AppStorage(ThemeKind.storageKey) private var themeKind: ThemeKind = .classic

    var body: some Scene {
        WindowGroup {
            let theme = themed(themeKind)
            ContentView()
                .environment(store)
                .environment(\.theme, theme)
                .tint(theme.isClassic ? nil : theme.accent)
                .fontDesign(theme.fontDesign)
                .preferredColorScheme(theme.colorScheme ?? appearance.colorScheme)
                // Rebuilt on a theme change, so every color and background picks it up at once.
                .id(themeKind)
                .task {
                    BackendConfiguration.shareWithExtensions()
                    NotificationManager.shared.configure(store: store)
                    LocationProvider.shared.start()
                    PhoneData.shared.configure(store: store)
                    await store.start()
                }
                .onOpenURL { store.handleOpen($0) }
                // Widgets set to "Same as app" follow the app's theme.
                .onChange(of: themeKind, initial: true) { _, kind in WidgetBridge.setAppTheme(kind) }
                .onChange(of: scenePhase) { _, phase in
                    store.appActivityChanged(phase == .active)
                    switch phase {
                    case .background: store.sceneDidEnterBackground()
                    case .active:
                        store.sceneDidBecomeActive()
                        LocationProvider.shared.refreshIfStale()
                    default: break
                    }
                }
        }
    }

    private func themed(_ kind: ThemeKind) -> Theme {
        Theme.current = kind.theme
        return kind.theme
    }
}
