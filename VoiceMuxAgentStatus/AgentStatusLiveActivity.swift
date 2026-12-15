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
                AgentStatusDotCount(state: .working, count: state.counts.working, isCurrent: state.isCurrent)
            } compactTrailing: {
                AgentStatusDotCount(state: .needsAttention, count: state.counts.waiting, isCurrent: state.isCurrent)
            } minimal: {
                let shown = AgentStatusViews.minimal(state.counts)
                AgentStatusDotCount(state: shown.state, count: shown.count, isCurrent: state.isCurrent, dotSize: 6)
            }
        }
    }
}
