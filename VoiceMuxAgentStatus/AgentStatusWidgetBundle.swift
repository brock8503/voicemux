import SwiftUI
import WidgetKit

/// The VoiceMux widget extension: only the agent status Live Activity.
@main
struct AgentStatusWidgetBundle: WidgetBundle {
    var body: some Widget {
        AgentStatusLiveActivity()
    }
}
