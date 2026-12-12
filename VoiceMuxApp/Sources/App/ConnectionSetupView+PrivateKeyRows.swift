import Combine
import SafariServices
import SwiftUI
import UIKit
import UniformTypeIdentifiers

extension ConnectionSetupView {
    func privateKeyEmptyRows() -> some View {
        VStack(alignment: .leading, spacing: 0) {
            privateKeyActionButton(
                title: "Import Private Key",
                systemImage: "square.and.arrow.down",
                accessibilityIdentifier: "connection.private-key.import"
            ) {
                presentPrivateKeyImporter()
            }

            privateKeyActionDivider()

            privateKeyActionButton(
                title: "Paste Private Key",
                systemImage: "doc.on.clipboard",
                accessibilityIdentifier: "connection.private-key.paste"
            ) {
                pastePrivateKeyFromClipboard()
            }

            privateKeyActionDivider()

            if SecureEnclaveSSHKey.isSupported {
                privateKeyActionButton(
                    title: "Generate Secure Enclave Key",
                    systemImage: "lock.shield",
                    accessibilityIdentifier: "connection.private-key.generate-secure-enclave",
                    showsDeviceKeyInfo: true
                ) {
                    generateSecureEnclaveKey()
                }

                privateKeyActionDivider()
            }

            privateKeyActionButton(
                title: "Generate ED25519 Key",
                systemImage: "key.horizontal",
                accessibilityIdentifier: "connection.private-key.generate"
            ) {
                generatePrivateKey()
            }
        }
    }

    func privateKeySelectedRows(_ inspection: SSHPrivateKeyInspection) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            privateKeySelectedSummary()

            privateKeySectionDivider()

            privateKeyCopyPublicKeyButton(inspection)

            privateKeySectionDivider()

            privateKeyInstallButton()

            privateKeySectionDivider()

            privateKeyChangeMenu()
        }
    }

    private func privateKeySelectedSummary() -> some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text(importedPrivateKeyTitle)
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                Text(importedPrivateKeySubtitle)
                    .font(VoiceMuxFont.footnote)
                    .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
                    .lineLimit(1)
            }

            Spacer(minLength: 12)

            if draft.secureEnclaveKey != nil {
                DeviceKeyInfoButton()
            }
        }
    }

    private func privateKeyCopyPublicKeyButton(_ inspection: SSHPrivateKeyInspection) -> some View {
        Button {
            copyPublicKey(inspection.publicKeyLine)
        } label: {
            privateKeyOutcomeLabel(
                title: "Copy Public Key",
                subtitle: "Add to ~/.ssh/authorized_keys on the server",
                systemImage: "doc.on.doc",
                outcome: publicKeyCopyMessage.map { message in
                    PrivateKeyActionOutcome(
                        message: message,
                        systemImage: "checkmark",
                        style: AnyShapeStyle(VoiceMuxAppPalette.sectionHeader),
                        accessibilityIdentifier: "connection.private-key.copy-status"
                    )
                }
            )
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("connection.private-key.copy-public")
    }

    private func privateKeyInstallButton() -> some View {
        let target: SSHPublicKeyInstallTarget?
        do {
            target = try publicKeyInstallTarget(draft)
        } catch {
            target = nil
        }
        let outcome: PrivateKeyActionOutcome? = if let confirmation = publicKeyInstallConfirmation,
                                                   let target,
                                                   confirmation.matches(target) {
            PrivateKeyActionOutcome(
                message: confirmation.success.message,
                systemImage: "checkmark.circle.fill",
                style: AnyShapeStyle(.green),
                accessibilityIdentifier: "connection.private-key.install-status"
            )
        } else {
            nil
        }

        return Button {
            dismissKeyboard()
            guard let target, let setupSessionID else { return }
            publicKeyInstallRequest = SSHPublicKeyInstallRequest(
                draft: draft,
                target: target,
                setupSessionID: setupSessionID
            )
        } label: {
            privateKeyOutcomeLabel(
                title: "Install on Server",
                subtitle: "Add this public key using a one-time password",
                systemImage: "square.and.arrow.down.on.square",
                outcome: outcome
            )
        }
        .buttonStyle(.plain)
        .disabled(isActionInProgress || target == nil || setupSessionID == nil)
        .accessibilityIdentifier("connection.private-key.install")
    }

    private func privateKeyOutcomeLabel(
        title: String,
        subtitle: String,
        systemImage: String,
        outcome: PrivateKeyActionOutcome?
    ) -> some View {
        ConnectionActionRowLabel(title: title, subtitle: subtitle, systemImage: systemImage, outcome: outcome)
    }

    func acceptPublicKeyInstallCompletion(
        _ completion: SSHPublicKeyInstallCompletion
    ) {
        let activeTarget: SSHPublicKeyInstallTarget
        do {
            activeTarget = try publicKeyInstallTarget(draft)
        } catch {
            return
        }
        guard completion.matchesActiveSetup(
            target: activeTarget,
            setupSessionID: setupSessionID
        ) else {
            return
        }
        publicKeyInstallConfirmation = SSHPublicKeyInstallConfirmation(
            success: completion.success,
            target: completion.target
        )
    }

    private func privateKeyChangeMenu() -> some View {
        Menu {
            Button {
                presentPrivateKeyImporter()
            } label: {
                Label("Import Different Key", systemImage: "square.and.arrow.down")
            }

            Button {
                pastePrivateKeyFromClipboard()
            } label: {
                Label("Paste Different Key", systemImage: "doc.on.clipboard")
            }

            Button {
                generatePrivateKey()
            } label: {
                Label("Generate New ED25519 Key", systemImage: "key.horizontal")
            }

            if SecureEnclaveSSHKey.isSupported {
                Button {
                    generateSecureEnclaveKey()
                } label: {
                    Label("Generate Secure Enclave Key", systemImage: "lock.shield")
                }
            }

            Button(role: .destructive) {
                removePrivateKey()
            } label: {
                Label("Remove Private Key", systemImage: "trash")
            }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "ellipsis.circle")
                    .font(VoiceMuxFont.font(.body, weight: .semibold))
                    .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
                    .frame(width: 22)

                VStack(alignment: .leading, spacing: 3) {
                    Text("Change Key")
                        .foregroundStyle(.primary)

                    Text("Import, paste, generate, remove")
                        .font(VoiceMuxFont.footnote)
                        .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
                }

                Spacer(minLength: 12)

                Image(systemName: "chevron.up.chevron.down")
                    .font(VoiceMuxFont.font(.footnote, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("connection.private-key.change")
    }

    func privateKeyPassphraseRow() -> some View {
        ConnectionTextInputRow(
            title: "Key Passphrase",
            placeholder: isClosing ? "" : "Required for encrypted keys",
            text: secureBinding(for: \.privateKeyPassphrase),
            focus: $focusedField,
            field: .privateKeyPassphrase,
            validationMessage: validation.privateKeyPassphrase,
            submitLabel: nextField(after: .privateKeyPassphrase) == nil ? .go : .next,
            isSecure: true,
            accessibilityIdentifier: Field.privateKeyPassphrase.accessibilityIdentifier,
            onSubmit: { advance(from: .privateKeyPassphrase) }
        )
    }

    /// `showsDeviceKeyInfo` adds the info button about keys made on this device, apart from the row's own tap.
    private func privateKeyActionButton(
        title: String,
        systemImage: String,
        accessibilityIdentifier: String,
        isDestructive: Bool = false,
        showsDeviceKeyInfo: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 0) {
            Button(action: action) {
                HStack(spacing: 12) {
                    Image(systemName: systemImage)
                        .font(VoiceMuxFont.font(.body, weight: .semibold))
                        .foregroundStyle(VoiceMuxAppPalette.secondary(when: !isDestructive, else: Color.red))
                        .frame(width: 22)

                    Text(title)
                        .foregroundStyle(isDestructive ? Color.red : Color.primary)
                        .lineLimit(1)

                    Spacer(minLength: 12)
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier(accessibilityIdentifier)

            if showsDeviceKeyInfo {
                DeviceKeyInfoButton()
            }
        }
    }

    private func privateKeyActionDivider() -> some View {
        Rectangle()
            .fill(LibraryHomePalette.separator)
            .frame(height: 1)
            .padding(.leading, 34)
    }

    private func privateKeySectionDivider() -> some View {
        Rectangle()
            .fill(LibraryHomePalette.separator)
            .frame(height: 1)
    }
}

/// What a private key action row shows once its action has run.
private typealias PrivateKeyActionOutcome = ConnectionActionOutcome
