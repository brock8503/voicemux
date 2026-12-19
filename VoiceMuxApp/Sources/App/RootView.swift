import Combine
import SafariServices
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct RootView: View {
    private let dependencies: Result<VoiceMuxAppDependencies, Error>

    init(dependencies: Result<VoiceMuxAppDependencies, Error> = VoiceMuxAppDependencies.launch()) {
        self.dependencies = dependencies
    }

    var body: some View {
        // Stock views (Form rows, labels, toggles, pickers, field placeholders) take this face
        // unless they set their own.
        liveBody
            .font(VoiceMuxFont.body)
    }

    @ViewBuilder
    private var liveBody: some View {
        switch dependencies {
        case .success(let dependencies):
            VoiceMuxRootContentView(dependencies: dependencies)
        case .failure(let error):
            VoiceMuxFailurePanel(details: String(describing: error), onBackToHome: nil)
        }
    }
}

private struct VoiceMuxRootContentView: View {
    @State private var model: VoiceMuxRootModel
    @Environment(\.scenePhase) private var scenePhase
    @State private var shortcutStore: ShortcutStore
    @State private var tailscaleSSHCheckRequests: [TailscaleSSHCheckRequest]
    private let tailscaleSSHCheckEvents: AsyncStream<TailscaleSSHCheckEvent>
    /// Read once: SwiftUI makes this view again after the library has loaded, when the kept terminal is used up.
    @State private var launchLook: LaunchLook

    init(dependencies: VoiceMuxAppDependencies) {
        // The App's body builds this view once, so the model is made once.
        let model = VoiceMuxRootModel(dependencies: dependencies, windowSplitMemory: .current)
        model.startAgentStatus()
#if DEBUG
        if VoiceMuxRootModel.launchedForInProcessTests == nil { VoiceMuxRootModel.launchedForInProcessTests = model }
#endif
        _model = State(initialValue: model)
        _shortcutStore = State(
            initialValue: ShortcutStore(repository: dependencies.shortcutRepository)
        )
        _tailscaleSSHCheckRequests = State(initialValue: [])
        tailscaleSSHCheckEvents = dependencies.tailscaleSSHCheckEvents
        _launchLook = State(initialValue: LaunchLook(kept: dependencies.lastTerminal?.peek()))
    }

    var body: some View {
        Group {
            switch model.state {
            case .loading:
                VoiceMuxLaunchView(look: launchLook)
                    .task {
                        async let modelLoad: Void = model.load()
                        async let shortcutLoad: Void = shortcutStore.load()
                        _ = await (modelLoad, shortcutLoad)
                    }
                    // The shell reports the phase once built; a reopen waits on it here, before then.
                    .onChange(of: scenePhase, initial: true) { _, phase in
                        model.noteLaunchPhaseForReopen(isActive: phase == .active)
                    }

            case .library, .terminal:
                VoiceMuxWorkspaceShell(
                    model: model,
                    composer: model.composer,
                    shortcutStore: shortcutStore,
                    tailscaleSSHCheckRequest: currentTailscaleSSHCheckRequest
                )

            case .failed(let message):
                VoiceMuxFailurePanel(details: message) { Task { await model.showLibrary() } }
            }
        }
        // Shake to report attaches the same session lines Export Logs does.
        .onAppear { FeedbackReporter.sessionLines = { [model] in model.logExportSessionLines() } }
        // The toolbar's device additions name shortcuts, so the model follows the store's.
        .onReceive(shortcutStore.$snapshot.map(\.shortcuts).removeDuplicates()) { model.setDeviceShortcuts($0) }
        .onReceive(shortcutStore.$snapshot.map(\.tmuxHiddenKeys).removeDuplicates()) {
            model.setTmuxHiddenAliasKeys($0)
        }
        .task {
            for await event in tailscaleSSHCheckEvents {
                handleTailscaleSSHCheckEvent(event)
            }
        }
        // Up here, so Settings opened from Home or from a terminal can put a message into the composer.
        .environment(\.composerHistoryInsert, ComposerHistoryInsertAction { [composer = model.composer] text in
            composer.draft = composer.draft.isEmpty ? text : composer.draft + " " + text
            composer.open()
        })
#if DEBUG || VOICEMUX_LIVE_UI_TESTING
        .overlay(alignment: .topLeading) {
            if AgentDebugProbeModel.isActive {
                AgentDebugProbeView()
            }
        }
        .overlay(alignment: .topTrailing) {
            if SimulatedTmuxInputProbe.isActive {
                SimulatedTmuxInputProbeView()
            }
        }
        .overlay(alignment: .bottomLeading) {
            if ScreenHistoryProbe.isActive {
                ScreenHistoryProbeView()
            }
        }
#endif
    }

    private var currentTailscaleSSHCheckRequest: Binding<TailscaleSSHCheckRequest?> {
        Binding(
            get: { tailscaleSSHCheckRequests.first },
            set: { _ in }
        )
    }

    private func handleTailscaleSSHCheckEvent(_ event: TailscaleSSHCheckEvent) {
        switch event {
        case .presented(let request):
            if let index = tailscaleSSHCheckRequests.firstIndex(where: { $0.id == request.id }) {
                tailscaleSSHCheckRequests[index] = request
            } else {
                tailscaleSSHCheckRequests.append(request)
            }
        case .finished(let requestID):
            tailscaleSSHCheckRequests.removeAll { $0.id == requestID }
        }
    }
}

extension View {
    /// Puts a setting's source line under it, in the same Form row.
    func settingSourceLine<Line: View>(_ line: Line) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            self
            line
        }
    }
}

#if DEBUG
extension VoiceMuxRootModel {
    /// The model this launch's RootView keeps (SwiftUI's @State keeps the first one its init makes): in-process tests
    /// reach the app's state through it. `TestReset` clears it before each launch.
    @MainActor static weak var launchedForInProcessTests: VoiceMuxRootModel?
}
#endif
