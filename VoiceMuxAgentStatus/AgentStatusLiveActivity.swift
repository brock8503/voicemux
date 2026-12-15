import ActivityKit
import SwiftUI
import WidgetKit

/// How many coding agents are working (green) and waiting for a response (orange), in the Dynamic Island and on
/// the lock screen. The app keeps the counts; this only draws them. Tapping opens the app.
struct AgentStatusLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: AgentStatusAttributes.self) { context in
            AgentStatusLockScreenView(state: context.state, orb: context.attributes.orb)
                .activityBackgroundTint(Color.black.opacity(0.6))
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            let state = context.state
            return DynamicIsland {
                DynamicIslandExpandedRegion(.bottom) {
                    AgentStatusExpandedCounts(state: state)
                        .frame(maxWidth: .infinity)
                }
            } compactLeading: {
                AgentStatusCompactLeading(state: state, orb: context.attributes.orb)
            } compactTrailing: {
                AgentStatusCompactTrailing(state: state)
            } minimal: {
                AgentStatusMinimal(state: state, orb: context.attributes.orb)
            }
        }
    }
}
