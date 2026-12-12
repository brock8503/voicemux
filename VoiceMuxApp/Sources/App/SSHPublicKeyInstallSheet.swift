import SwiftUI

struct SSHPublicKeyInstallSheet: View {
    let onSuccess: (SSHPublicKeyInstallCompletion) -> Void

    private let target: SSHPublicKeyInstallTarget
    private let setupSessionID: UUID
    @StateObject private var coordinator: SSHPublicKeyInstallCoordinator
    @State private var operationTask: Task<Void, Never>?
    @State private var didComplete = false

    init(
        draft: TmuxConnectionDraft,
        target: SSHPublicKeyInstallTarget,
        setupSessionID: UUID,
        onPreflight: @escaping @MainActor (
            TmuxConnectionDraft
        ) async throws -> SSHPublicKeyPreflightOutcome,
        onAppend: @escaping @MainActor (
            TmuxConnectionDraft,
            String
        ) async throws -> Void,
        onVerify: @escaping @MainActor (
            TmuxConnectionDraft
        ) async throws -> Void,
        onTrustHostKey: @escaping @MainActor (
            SSHHostKeyTrustChallenge
        ) throws -> Void,
        onSuccess: @escaping (SSHPublicKeyInstallCompletion) -> Void
    ) {
        self.target = target
        self.setupSessionID = setupSessionID
        self.onSuccess = onSuccess
        _coordinator = StateObject(
            wrappedValue: SSHPublicKeyInstallCoordinator(
                draft: draft,
                onPreflight: onPreflight,
                onAppend: onAppend,
                onVerify: onVerify,
                onTrustHostKey: onTrustHostKey
            )
        )
    }

    var body: some View {
        Form {
            Section {
                phaseContent
            }
            .homeListRowSurface()
        }
        .libraryHomeGroupedScrollBackground()
        .navigationTitle("Install on Server")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            start {
                await coordinator.preflight()
            }
        }
        .onDisappear {
            operationTask?.cancel()
            operationTask = nil
            coordinator.cancel()
        }
        .onChange(of: coordinator.phase) { _, phase in
            switch phase {
            case .alreadyInstalled:
                complete(.alreadyInstalled)
            case .installed:
                complete(.installed)
            default:
                break
            }
        }
        .alert(
            hostTrustTitle,
            isPresented: hostTrustIsPresented
        ) {
            if coordinator.pendingTrust?.challenge.receivedKeyFingerprint != nil {
                Button(hostTrustActionTitle) {
                    confirmHostTrust()
                }
                .accessibilityIdentifier("connection.private-key.host-trust-confirm")
            }

            Button("Cancel", role: .cancel) {
                coordinator.rejectHostTrust()
            }
        } message: {
            Text(hostTrustMessage)
        }
    }

    @ViewBuilder
    private var phaseContent: some View {
        switch coordinator.phase {
        case .idle, .preflighting:
            ProgressView("Checking public key")

        case .passwordRequired:
            VStack(alignment: .leading, spacing: 12) {
                Text("Enter the server password once to install this public key.")
                    .foregroundStyle(VoiceMuxAppPalette.sectionHeader)

                SecureField("Server password", text: $coordinator.password)
                    .textContentType(.password)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .accessibilityIdentifier("connection.private-key.install-password")

                if let passwordError = coordinator.passwordError {
                    Text(passwordError)
                        .font(VoiceMuxFont.footnote)
                        .foregroundStyle(ErrorSeverity.error.text)
                }

                Button("Install Public Key") {
                    start {
                        await coordinator.submitPassword()
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(coordinator.password.isEmpty)
                .accessibilityIdentifier("connection.private-key.install-confirm")
            }
            .padding(.vertical, 4)

        case .appending:
            ProgressView("Installing public key")

        case .verifying:
            ProgressView("Verifying public key")

        case .alreadyInstalled:
            installStatus(SSHPublicKeyInstallSuccess.alreadyInstalled.message)

        case .installed:
            installStatus(SSHPublicKeyInstallSuccess.installed.message)

        case .failed(let message):
            Text(message)
                .foregroundStyle(ErrorSeverity.error.text)
                .accessibilityIdentifier("connection.private-key.install-status")
        }
    }

    private func installStatus(_ message: String) -> some View {
        Label {
            Text(message)
                .accessibilityIdentifier("connection.private-key.install-status")
        } icon: {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.green)
        }
    }

    private func start(
        _ operation: @escaping @MainActor () async -> Void
    ) {
        operationTask?.cancel()
        operationTask = Task { @MainActor in
            await operation()
        }
    }

    private func complete(_ success: SSHPublicKeyInstallSuccess) {
        guard !didComplete else { return }
        didComplete = true
        onSuccess(
            SSHPublicKeyInstallCompletion(
                success: success,
                target: target,
                setupSessionID: setupSessionID
            )
        )
    }

    private var hostTrustIsPresented: Binding<Bool> {
        Binding(
            get: { coordinator.pendingTrust != nil },
            set: { isPresented in
                if !isPresented, coordinator.pendingTrust != nil {
                    coordinator.rejectHostTrust()
                }
            }
        )
    }

    private var hostTrustCopy: ErrorCopy.HostKey? {
        coordinator.pendingTrust.map { ErrorCopy.HostKey($0.challenge) }
    }

    private var hostTrustTitle: String {
        hostTrustCopy?.title ?? ""
    }

    private var hostTrustActionTitle: String {
        hostTrustCopy?.trust ?? ""
    }

    /// The fingerprint after the words, on lines that wrap where the key does, as the server page's alert has it.
    private var hostTrustMessage: String {
        guard let challenge = coordinator.pendingTrust?.challenge, let copy = hostTrustCopy else {
            return ""
        }
        return challenge.receivedKeyFingerprintLines.map { "\(copy.message)\n\n\($0)" } ?? copy.message
    }

    private func confirmHostTrust() {
        guard let retryPhase = coordinator.trustPendingHostKey() else {
            return
        }
        start {
            await coordinator.retryTrustedPhase(retryPhase)
        }
    }

}
