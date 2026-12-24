import Foundation
import WidgetKit

/// What the home screen widget needs from the app, kept in the App Group both can read:
/// the app's theme (for widgets set to "Same as app") and the orchestrator's name. The widget
/// fetches the quote of the day itself.
enum WidgetBridge {
    static let group = "group.com.thewintershadow.house.elves"

    private static var shared: UserDefaults? { UserDefaults(suiteName: group) }

    static func setAppTheme(_ kind: ThemeKind) {
        guard shared?.string(forKey: "widget.appTheme") != kind.rawValue else { return }
        shared?.set(kind.rawValue, forKey: "widget.appTheme")
        WidgetCenter.shared.reloadAllTimelines()
    }

    static func setOrchestratorName(_ name: String) {
        guard shared?.string(forKey: "widget.name") != name else { return }
        shared?.set(name, forKey: "widget.name")
        WidgetCenter.shared.reloadAllTimelines()
    }
}
