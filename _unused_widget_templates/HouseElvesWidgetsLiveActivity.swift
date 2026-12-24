//
//  HouseElvesWidgetsLiveActivity.swift
//  HouseElvesWidgets
//
//  Created by Elijah Winter on 12/3/26.
//

import ActivityKit
import WidgetKit
import SwiftUI

struct HouseElvesWidgetsAttributes: ActivityAttributes {
    public struct ContentState: Codable, Hashable {
        // Dynamic stateful properties about your activity go here!
        var emoji: String
    }

    // Fixed non-changing properties about your activity go here!
    var name: String
}

struct HouseElvesWidgetsLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: HouseElvesWidgetsAttributes.self) { context in
            // Lock screen/banner UI goes here
            VStack {
                Text("Hello \(context.state.emoji)")
            }
            .activityBackgroundTint(Color.cyan)
            .activitySystemActionForegroundColor(Color.black)

        } dynamicIsland: { context in
            DynamicIsland {
                // Expanded UI goes here.  Compose the expanded UI through
                // various regions, like leading/trailing/center/bottom
                DynamicIslandExpandedRegion(.leading) {
                    Text("Leading")
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Text("Trailing")
                }
                DynamicIslandExpandedRegion(.bottom) {
                    Text("Bottom \(context.state.emoji)")
                    // more content
                }
            } compactLeading: {
                Text("L")
            } compactTrailing: {
                Text("T \(context.state.emoji)")
            } minimal: {
                Text(context.state.emoji)
            }
            .widgetURL(URL(string: "http://www.apple.com"))
            .keylineTint(Color.red)
        }
    }
}

extension HouseElvesWidgetsAttributes {
    fileprivate static var preview: HouseElvesWidgetsAttributes {
        HouseElvesWidgetsAttributes(name: "World")
    }
}

extension HouseElvesWidgetsAttributes.ContentState {
    fileprivate static var smiley: HouseElvesWidgetsAttributes.ContentState {
        HouseElvesWidgetsAttributes.ContentState(emoji: "😀")
     }
     
     fileprivate static var starEyes: HouseElvesWidgetsAttributes.ContentState {
         HouseElvesWidgetsAttributes.ContentState(emoji: "🤩")
     }
}

#Preview("Notification", as: .content, using: HouseElvesWidgetsAttributes.preview) {
   HouseElvesWidgetsLiveActivity()
} contentStates: {
    HouseElvesWidgetsAttributes.ContentState.smiley
    HouseElvesWidgetsAttributes.ContentState.starEyes
}
