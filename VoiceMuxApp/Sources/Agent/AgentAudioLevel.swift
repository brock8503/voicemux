import Foundation

/// The conversation's audio level, the louder of the agent's voice and the microphone, observed on its own by the
/// views that draw it.
@MainActor final class AgentAudioLevel: ObservableObject {
    /// How many past levels `history` keeps, and how far apart: the large orb's wave spans about half a second.
    static let historyLength = 7
    static let historyInterval: Duration = .milliseconds(80)

    // Not `@Published`: each `record` announces one change for both, so the views redraw once per tick.
    private(set) var level: Float = 0
    /// The level at each of the last `historyLength` steps, oldest first.
    private(set) var history: [Float] = Array(repeating: 0, count: historyLength)

    private var agent: Float = 0
    private var mic: Float = 0
    private var lastStep: ContinuousClock.Instant?
    private let now: () -> ContinuousClock.Instant

    init(now: @escaping () -> ContinuousClock.Instant = { .now }) {
        self.now = now
    }

    /// Records a new level from the agent's voice, the microphone, or both.
    func record(agent: Float? = nil, mic: Float? = nil) {
        objectWillChange.send()
        if let agent { self.agent = agent }
        if let mic { self.mic = mic }
        level = max(self.agent, self.mic)
        let time = now()
        if let lastStep, time - lastStep < Self.historyInterval { return }
        lastStep = time
        history = Array((history + [level]).suffix(Self.historyLength))
    }

    func reset() {
        objectWillChange.send()
        agent = 0
        mic = 0
        level = 0
        lastStep = nil
        history = Array(repeating: 0, count: Self.historyLength)
    }
}
