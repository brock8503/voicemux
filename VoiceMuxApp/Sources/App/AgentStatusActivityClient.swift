import ActivityKit
import Foundation

/// What the agent status controller asks of ActivityKit, so its lifecycle can be tested without it.
@MainActor
protocol AgentStatusActivityClient: AnyObject {
    /// Whether the user allows Live Activities for the app (Settings > VoiceMux > Live Activities).
    var areActivitiesEnabled: Bool { get }
    /// Ends every agent status activity, including ones a killed launch left behind.
    func endAll() async
    func start(_ state: AgentStatusAttributes.ContentState, staleDate: Date?) throws
    func update(_ state: AgentStatusAttributes.ContentState, staleDate: Date?) async
    func end() async
}

/// The client that runs the real Live Activity. It keeps the activity's id, not the activity, and finds it again
/// off the main actor for each change: an `Activity` isn't Sendable, so one held here couldn't be handed to
/// ActivityKit's async calls.
@MainActor
final class ActivityKitAgentStatusClient: AgentStatusActivityClient {
    private var activityID: String?
    /// The orb's colours for a new activity: the theme on screen as it starts. An activity keeps them for its life.
    private let orb: @MainActor () -> AgentOrbColors

    init(orb: @escaping @MainActor () -> AgentOrbColors) {
        self.orb = orb
    }

    var areActivitiesEnabled: Bool { ActivityAuthorizationInfo().areActivitiesEnabled }

    func endAll() async {
        activityID = nil
        for leftover in Activity<AgentStatusAttributes>.activities {
            await leftover.end(nil, dismissalPolicy: .immediate)
        }
    }

    func start(_ state: AgentStatusAttributes.ContentState, staleDate: Date?) throws {
        activityID = try Activity.request(
            attributes: AgentStatusAttributes(orb: orb()),
            content: ActivityContent(state: state, staleDate: staleDate),
            pushType: nil
        ).id
    }

    func update(_ state: AgentStatusAttributes.ContentState, staleDate: Date?) async {
        guard let activityID else { return }
        await Self.update(activityID, ActivityContent(state: state, staleDate: staleDate))
    }

    func end() async {
        guard let ending = activityID else { return }
        activityID = nil
        await Self.end(ending)
    }

    private nonisolated static func update(
        _ id: String,
        _ content: ActivityContent<AgentStatusAttributes.ContentState>
    ) async {
        await Activity<AgentStatusAttributes>.activities.first { $0.id == id }?.update(content)
    }

    private nonisolated static func end(_ id: String) async {
        await Activity<AgentStatusAttributes>.activities.first { $0.id == id }?.end(nil, dismissalPolicy: .immediate)
    }
}
