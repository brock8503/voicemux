import XCTest
@testable import VoiceMux

/// A failed preflight or verification ends the install with the error, next to the append failures
/// `SSHPublicKeyInstallCoordinatorTests` covers.
@MainActor final class SSHPublicKeyInstallFailureTests: XCTestCase {
    private struct Failed: LocalizedError {
        let errorDescription: String?
    }

    private func coordinator(
        preflight: @escaping @MainActor (TmuxConnectionDraft) async throws -> SSHPublicKeyPreflightOutcome = { _ in
            .passwordRequired
        },
        verify: @escaping @MainActor (TmuxConnectionDraft) async throws -> Void = { _ in }
    ) -> SSHPublicKeyInstallCoordinator {
        SSHPublicKeyInstallCoordinator(
            draft: TmuxConnectionDraft(), onPreflight: preflight, onAppend: { _, _ in }, onVerify: verify,
            onTrustHostKey: { _ in }
        )
    }

    func testAFailedPreflightEndsWithItsErrorAndKeepsThePassword() async {
        let coordinator = coordinator(preflight: { _ in throw Failed(errorDescription: "No route to host.") })
        coordinator.password = "typed early"

        await coordinator.preflight()

        XCTAssertEqual(coordinator.phase, .failed("No route to host."))
        XCTAssertEqual(coordinator.password, "typed early")
        XCTAssertNil(coordinator.passwordError)
        XCTAssertNil(coordinator.pendingTrust)
    }

    func testAPasswordRejectedAtVerificationIsAFailureNotAPasswordRetry() async {
        let coordinator = coordinator(verify: { _ in throw SSHPublicKeyInstallerError.passwordRejected })
        await coordinator.preflight()
        coordinator.password = "one-time-password"

        await coordinator.submitPassword()

        XCTAssertEqual(coordinator.phase, .failed(SSHPublicKeyInstallerError.passwordRejected.localizedDescription))
        XCTAssertEqual(coordinator.password, "")
        XCTAssertNil(coordinator.passwordError)
    }

    func testAKeyAlreadyInstalledClearsThePassword() async {
        let coordinator = coordinator(preflight: { _ in .alreadyInstalled })
        coordinator.password = "typed early"

        await coordinator.preflight()

        XCTAssertEqual(coordinator.phase, .alreadyInstalled)
        XCTAssertEqual(coordinator.password, "")
    }
}
