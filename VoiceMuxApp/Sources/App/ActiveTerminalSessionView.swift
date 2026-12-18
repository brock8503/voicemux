import Combine
import SafariServices
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct ActiveTerminalSessionView: View {
    let entry: ActiveTerminalScreenEntry
    let isSelected: Bool
    let isAppSheetPresented: Bool
    let composer: GhosttyComposerModel
    let shortcutStore: ShortcutStore
    let onReconnect: () -> Void
    let onCloseSession: () -> Void
    let onRestartSession: () -> Void
    let onUpdateCredentials: () -> Void
    let onEditServer: () -> Void
    let onTrustHostKey: () -> Void
    let onReconnectedScreenDrawn: () -> Void
    let onTextPinch: (GhosttyTextPinch) -> Void
    let onShowSessions: () -> Void
    let onShowLibrary: () -> Void
    let navigationContext: () -> TerminalNavigationContext

    @StateObject private var previewSession: TerminalPreviewSession

    init(
        entry: ActiveTerminalScreenEntry,
        isSelected: Bool,
        isAppSheetPresented: Bool,
        composer: GhosttyComposerModel,
        shortcutStore: ShortcutStore,
        onReconnect: @escaping () -> Void,
        onCloseSession: @escaping () -> Void,
        onRestartSession: @escaping () -> Void,
        onUpdateCredentials: @escaping () -> Void,
        onEditServer: @escaping () -> Void,
        onTrustHostKey: @escaping () -> Void,
        onReconnectedScreenDrawn: @escaping () -> Void,
        onTextPinch: @escaping (GhosttyTextPinch) -> Void,
        onShowSessions: @escaping () -> Void,
        onShowLibrary: @escaping () -> Void,
        navigationContext: @escaping () -> TerminalNavigationContext
    ) {
        self.entry = entry
        self.isSelected = isSelected
        self.isAppSheetPresented = isAppSheetPresented
        self.composer = composer
        self.shortcutStore = shortcutStore
        self.onReconnect = onReconnect
        self.onCloseSession = onCloseSession
        self.onRestartSession = onRestartSession
        self.onUpdateCredentials = onUpdateCredentials
        self.onEditServer = onEditServer
        self.onTrustHostKey = onTrustHostKey
        self.onReconnectedScreenDrawn = onReconnectedScreenDrawn
        self.onTextPinch = onTextPinch
        self.onShowSessions = onShowSessions
        self.onShowLibrary = onShowLibrary
        self.navigationContext = navigationContext
        _previewSession = StateObject(
            wrappedValue: TerminalPreviewSession(
                client: entry.terminalPreviewClientFactory(),
                serverDisplayName: entry.runtime.target.server.displayName
            )
        )
    }

    var body: some View {
        Group {
            switch entry.runtime {
            case .tmux(let model):
                screen(model.terminalScreenAdapter)
            }
        }
        .onAppear(perform: registerPreviewOpener)
        .sheet(isPresented: previewSheetBinding) {
            TerminalPreviewView(
                session: previewSession,
                terminalTheme: entry.presentation.terminalTheme,
                terminalSettings: entry.terminalSettings
            )
        }
    }

    /// The preview sheet is up while the session has something to show; a swipe down closes the preview.
    private var previewSheetBinding: Binding<Bool> {
        Binding(
            get: { previewSession.isPresented },
            set: { isPresented in
                if !isPresented, previewSession.isPresented { previewSession.close() }
            }
        )
    }

    private func screen<Model: GhosttyTerminalScreenModeling>(_ model: Model) -> some View {
        GhosttySurfaceScreen(
            model: model,
            presentation: entry.presentation,
            isSelected: isSelected,
            composer: composer,
            reconnectCarryover: entry.reconnectCarryover,
            isTerminalCovered: isAppSheetPresented || previewSession.isPresented,
            previewDrawerTop: previewSession.drawerTop,
            shortcutStore: shortcutStore,
            attachmentTransferServiceFactory: entry.attachmentTransferServiceFactory,
            shellHistory: entry.shellHistory,
            onPreviewSelection: previewSelectionHandler,
            onReconnect: onReconnect,
            onCloseSession: onCloseSession,
            onRestartSession: onRestartSession,
            onShowSessions: onShowSessions,
            onShowLibrary: onShowLibrary,
            navigationContext: navigationContext,
            onUpdateCredentials: onUpdateCredentials,
            onEditServer: onEditServer,
            onTrustHostKey: onTrustHostKey,
            onReconnectedScreenDrawn: onReconnectedScreenDrawn,
            onTextPinch: onTextPinch
        )
    }

    /// The voice agent's `open_link` opens this drawer as a tap does. The model is held weakly, so the registry
    /// doesn't keep a closed terminal.
    private func registerPreviewOpener() {
        switch entry.runtime {
        case .tmux(let model):
            TerminalPreviewOpeners.register({ [previewSession, weak model] surfaceID, candidate in
                guard let model, previewSession.canOpenPreview else { return false }
                previewSession.open(
                    candidate,
                    resolvingPathWith: TerminalRuntime.tmux(model).terminalPreviewPathResolver(
                        for: candidate, from: surfaceID
                    )
                )
                return true
            }, for: model)
        }
    }

    /// A preview resolves a relative path in the directory of the pane it was printed in.
    private var previewSelectionHandler: ((UUID, TerminalPreviewCandidate) -> Void)? {
        guard previewSession.canOpenPreview else { return nil }
        let runtime = entry.runtime
        return { [previewSession] surfaceID, candidate in
            previewSession.open(
                candidate,
                resolvingPathWith: runtime.terminalPreviewPathResolver(
                    for: candidate,
                    from: surfaceID
                )
            )
        }
    }
}
