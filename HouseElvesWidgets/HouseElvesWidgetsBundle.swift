import SwiftUI
import WidgetKit

@main
struct HouseElvesWidgetsBundle: WidgetBundle {
    var body: some Widget {
        AskDobbyWidget()
        #if !targetEnvironment(macCatalyst)
        HouseElvesLiveActivity()
        #endif
    }
}
