import Combine
import SafariServices
import SwiftUI
import UIKit
import UniformTypeIdentifiers

extension VoiceMuxWorkspaceShell {
    var terminalSettingsSaveFailureIsPresented: Binding<Bool> {
        Binding(
            get: { model.terminalSettingsSaveFailed && isClearOfDrawer(.settingsSaveFailure) },
            set: { isPresented in
                guard !isPresented else { return }
                model.dismissTerminalSettingsSaveFailure()
            }
        )
    }

    var showsConnectionSetupSheet: Bool {
        model.connectionSetup != nil && !model.isConnectionSetupInWizard && !isSessionSwitcherPresented
    }

    @ViewBuilder
    var connectionSetupSheet: some View {
        if let setup = model.connectionSetup ?? lastConnectionSetup.setup {
            NavigationStack {
                connectionSetupView(
                    setup,
                    showsServerSummaryForNewSession: connectionSetupSheetShowsServerSummary,
                    isClosing: model.connectionSetup == nil,
                    onSave: saveConnectionSetupSheet
                )
                .background {
                    // Drawn with the secure fields emptied: only now may a sheet holding a password go.
                    if model.connectionSetup == nil {
                        Color.clear.onAppear(perform: dismissClosedSetupSheet)
                    }
                }
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button {
                            closeConnectionSetup(setup)
                        } label: {
                            Image(systemName: "xmark")
                        }
                        .accessibilityLabel("Cancel")
                        .accessibilityIdentifier("connection.cancel")
                        .disabled(model.isSetupActionInProgress)
                        // On the X, so iOS presents the question from the button that closes the sheet, for a
                        // refused pull too.
                        .alert(
                            "Discard Changes?",
                            isPresented: $isConfirmingSetupDiscard,
                            presenting: discardMessage(for: setup.mode)
                        ) { _ in
                            Button("Discard", role: .destructive) {
                                model.cancelSetup()
                            }
                            .accessibilityIdentifier("connection.discard")
                            Button("Keep Editing", role: .cancel) {}
                                .accessibilityIdentifier("connection.keep-editing")
                        } message: { message in
                            Text(message)
                        }
                    }
                }
            }
            .presentationDetents(presentationDetents(for: setup.mode))
            .presentationDragIndicator(.visible)
            // A pull closes the sheet as the X does, except while it's connecting, and asks first when something
            // has been entered in a server form. A sheet holding a password closes through the X's path even
            // untouched: that empties the password fields before the sheet goes, and closing with them filled makes
            // iOS offer to save them.
            .interactiveDismissDisabled(
                model.isSetupActionInProgress || asksBeforeDiscarding(setup) || holdsSecretText(setup.draft)
            )
            .onSheetDismissAttempt {
                guard !model.isSetupActionInProgress else { return }
                closeConnectionSetup(setup)
            }
            .onChange(of: isConfirmingSetupDiscard) { _, isAsking in
                setupDiscardQuestion.wasShowing = isAsking
                guard !isAsking, setupDiscardQuestion.asksAgainOnceClosed else { return }
                setupDiscardQuestion.asksAgainOnceClosed = false
                // SwiftUI finishes closing the last question later in this same update, and drops one asked before
                // then.
                DispatchQueue.main.async {
                    if let setup = model.connectionSetup, asksBeforeDiscarding(setup) {
                        isConfirmingSetupDiscard = true
                    }
                }
            }
            .voicemuxSheetPresentationBackground()
            .alert(
                setupSubmissionIssueTitle(setup.submissionIssue),
                isPresented: setupSubmissionIssueIsPresented(setup.submissionIssue),
                presenting: setup.submissionIssue
            ) { issue in
                setupSubmissionIssueActions(
                    issue,
                    setupSessionID: model.setupSessionID
                )
            } message: { issue in
                Text(setupSubmissionIssueMessage(issue))
            }
        }
    }

    /// What discarding loses, under the question's title, for the forms that ask first. A server form holds a host,
    /// a user and a key or password; a session form holds only a name, so it closes without asking.
    private func discardMessage(for mode: VoiceMuxRootModel.SetupMode) -> String? {
        switch mode {
        case .newServer:
            "The new server won't be saved."
        case .editServer:
            "Your changes to this server won't be saved."
        case .newWorkspace, .editWorkspace:
            nil
        }
    }

    /// Whether closing the setup asks first: something has been entered in a form that asks.
    private func asksBeforeDiscarding(_ setup: VoiceMuxRootModel.ConnectionSetupState) -> Bool {
        setup.hasChanges && discardMessage(for: setup.mode) != nil
    }

    /// Dismisses the setup sheet once the model has let go of its setup. On the next turn: SwiftUI drops content
    /// changes made in the update that dismisses a sheet.
    func dismissClosedSetupSheet() {
        DispatchQueue.main.async {
            isConnectionSetupSheetPresented = showsConnectionSetupSheet
        }
    }

    func holdsSecretText(_ draft: TmuxConnectionDraft) -> Bool {
        !draft.password.isEmpty || !draft.privateKeyPassphrase.isEmpty
    }

    /// The X, and a pull the sheet held: closes the setup, asking first when something has been entered in a server
    /// form. The keyboard goes with the sheet.
    private func closeConnectionSetup(_ setup: VoiceMuxRootModel.ConnectionSetupState) {
        guard !asksBeforeDiscarding(setup) else {
            askToDiscard()
            return
        }
        model.cancelSetup()
    }

    /// Shows the discard question at once, as iOS's own apps do. iOS reports a question closed only once its close
    /// animation has ended, and SwiftUI finishes closing it in the update after that; one asked before then is shown
    /// once it has.
    private func askToDiscard() {
        if isConfirmingSetupDiscard || setupDiscardQuestion.wasShowing {
            setupDiscardQuestion.asksAgainOnceClosed = true
        } else {
            isConfirmingSetupDiscard = true
        }
    }

    private func setupSubmissionIssueIsPresented(
        _ issue: VoiceMuxRootModel.ConnectionSetupState.SubmissionIssue?
    ) -> Binding<Bool> {
        Binding(
            get: {
                guard let issue else { return false }
                return model.connectionSetup?.submissionIssue == issue
            },
            set: { isPresented in
                guard !isPresented, let issue else { return }
                model.dismissSetupSubmissionIssue(issue)
            }
        )
    }

    private func setupSubmissionIssueTitle(
        _ issue: VoiceMuxRootModel.ConnectionSetupState.SubmissionIssue?
    ) -> String {
        switch issue {
        case .hostKeyTrustRequired:
            "Trust This Server?"
        case .verificationFailed, nil:
            "Couldn’t Add Server"
        case .saveFailed:
            "Server Wasn’t Saved"
        }
    }

    @ViewBuilder
    private func setupSubmissionIssueActions(
        _ issue: VoiceMuxRootModel.ConnectionSetupState.SubmissionIssue,
        setupSessionID: UUID?
    ) -> some View {
        switch issue {
        case .hostKeyTrustRequired(let challenge):
            Button("Cancel", role: .cancel) {
                model.dismissSetupSubmissionIssue(issue)
            }
            if challenge.receivedKeyFingerprint != nil {
                Button(challenge.kind == .changed ? "Update Trust" : "Trust Server") {
                    if model.trustNewServerHostKey(
                        challenge,
                        setupSessionID: setupSessionID
                    ) {
                        saveConnectionSetupSheet()
                    }
                }
            }
        case .verificationFailed, .saveFailed:
            Button("OK", role: .cancel) {
                model.dismissSetupSubmissionIssue(issue)
            }
        }
    }

    private func setupSubmissionIssueMessage(
        _ issue: VoiceMuxRootModel.ConnectionSetupState.SubmissionIssue
    ) -> String {
        switch issue {
        case .hostKeyTrustRequired(let challenge):
            sshHostKeyTrustMessage(for: challenge)
        case .verificationFailed(let message):
            message
        case .saveFailed:
            "Your details are still here. Try again."
        }
    }

    var terminalNewSessionSetup: VoiceMuxRootModel.ConnectionSetupState? {
        guard isSessionSwitcherPresented,
              let setup = model.connectionSetup,
              case .newWorkspace = setup.mode else {
            return nil
        }
        return setup
    }

    private func presentationDetents(
        for mode: VoiceMuxRootModel.SetupMode
    ) -> Set<PresentationDetent> {
        switch mode {
        case .newServer, .editServer:
            [.large]
        case .newWorkspace, .editWorkspace:
            [.medium, .large]
        }
    }

    func connectionSetupView(
        _ setup: VoiceMuxRootModel.ConnectionSetupState,
        showsServerSummaryForNewSession: Bool,
        isClosing: Bool,
        onSave: @escaping @MainActor () -> Void
    ) -> some View {
        let setupSessionID = model.setupSessionID
        let serverID = setup.mode.existingServerID
        let checkedBackends = setupCheckedBackends(setup)
        return ConnectionSetupView(
            draft: setup.draft,
            validation: setup.validation,
            mode: setup.mode,
            setupSessionID: setupSessionID,
            isActionInProgress: model.isSetupActionInProgress,
            showsServerSummaryForNewSession: showsServerSummaryForNewSession,
            backendProblems: setupBackendProblems(serverID: serverID, checkedBackends: checkedBackends),
            foundExecutables: setupFoundExecutables(serverID: serverID, checkedBackends: checkedBackends),
            opensAdvanced: setupOpensAdvanced(setup),
            isClosing: isClosing,
            onChange: model.updateDraft,
            onConnect: onSave,
            publicKeyInstallTarget: { draft in
                try model.publicKeyInstallTarget(for: draft)
            },
            preflightPublicKeyInstallation: { draft in
                try await model.preflightPublicKeyInstallation(
                    draft,
                    setupSessionID: setupSessionID
                )
            },
            appendPublicKey: { draft, password in
                try await model.appendPublicKey(
                    draft,
                    password: password,
                    setupSessionID: setupSessionID
                )
            },
            verifyPublicKeyInstallation: { draft in
                try await model.verifyPublicKeyInstallation(
                    draft,
                    setupSessionID: setupSessionID
                )
            },
            trustSetupHostKey: { challenge in
                try model.trustSetupHostKey(
                    challenge,
                    setupSessionID: setupSessionID
                )
            }
        )
    }

    /// The backends the server's last check describes: an edited path, address or account wasn't checked, so the
    /// server's last check doesn't describe it.
    func setupCheckedBackends(_ setup: VoiceMuxRootModel.ConnectionSetupState) -> Set<SessionBackend> {
        setup.mode.existingServerID.flatMap { model.library.server(id: $0) }.map { server in
            Set([SessionBackend.tmux].filter { setup.draft.checksSameExecutable(as: server, for: $0) })
        } ?? []
    }

    /// The last check's problems with the backends it describes.
    func setupBackendProblems(
        serverID: SavedServer.ID?,
        checkedBackends: Set<SessionBackend>
    ) -> [SessionBackend: BackendProblem] {
        serverID.map { serverID in
            model.discoveryNotices(for: serverID).backendProblems.filter { checkedBackends.contains($0.key) }
        } ?? [:]
    }

    /// The executables the last check found for the backends it describes.
    func setupFoundExecutables(
        serverID: SavedServer.ID?,
        checkedBackends: Set<SessionBackend>
    ) -> [SessionBackend: String] {
        let discovery = model.sessionDiscovery(for: serverID)
        return Dictionary(uniqueKeysWithValues: checkedBackends.compactMap { backend in
            discovery[backend].executablePath.map { (backend, $0) }
        })
    }

    /// Whether the setup opens with Advanced shown: when the server's saved backends have a problem.
    func setupOpensAdvanced(_ setup: VoiceMuxRootModel.ConnectionSetupState) -> Bool {
        setup.mode.existingServerID.map { serverID in
            model.discoveryNotices(for: serverID).showsBackendProblem(
                savedBackends: Set(model.library.workspaces(for: serverID).map(\.backend))
            )
        } ?? false
    }

    private func saveConnectionSetupSheet() {
        Task {
            if let serverID = await model.saveAndConnect() {
                presentedServerID = serverID
            }
        }
    }

    func saveSessionFromTerminal() {
        Task {
            _ = await model.saveAndConnect()
            if model.connectionSetup == nil {
                isSessionSwitcherPresented = false
            }
        }
    }

    func cancelSessionSetupIfNeeded() {
        guard let mode = model.connectionSetup?.mode,
              case .newWorkspace = mode else { return }
        model.cancelSetup()
    }
}
