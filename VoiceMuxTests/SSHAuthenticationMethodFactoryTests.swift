@preconcurrency import Citadel
import CryptoKit
import NIOCore
import NIOEmbedded
@preconcurrency import NIOSSH
import XCTest
@testable import VoiceMux

final class SSHAuthenticationMethodFactoryTests: XCTestCase {
    func testNoneDelegateOffersNoneAuthenticationExactlyOnce() async throws {
        let eventLoop = EmbeddedEventLoop()
        let delegate = NoneSSHAuthenticationDelegate(username: "demo")
        let firstOffer = eventLoop.makePromise(
            of: NIOSSHUserAuthenticationOffer?.self
        )

        delegate.nextAuthenticationType(
            availableMethods: [],
            nextChallengePromise: firstOffer
        )

        let offer = try await firstOffer.futureResult.get()
        XCTAssertEqual(offer?.username, "demo")
        guard let offer, case .none = offer.offer else {
            return XCTFail("expected SSH none authentication")
        }

        let secondOffer = eventLoop.makePromise(
            of: NIOSSHUserAuthenticationOffer?.self
        )
        delegate.nextAuthenticationType(
            availableMethods: [],
            nextChallengePromise: secondOffer
        )

        do {
            _ = try await secondOffer.futureResult.get()
            XCTFail("expected the delegate to reject a second offer")
        } catch SSHClientError.allAuthenticationOptionsFailed {
        } catch {
            XCTFail("unexpected error: \(error)")
        }
    }

    /// A key made on this device that asks for the user itself on every use would ask in the middle of a login, so
    /// it needs replacing. One the Secure Enclave doesn't give back, as none is in the simulator, says only that,
    /// not that it's lost.
    func testADeviceKeyThatCantSignHereSaysWhy() {
        let publicKey = P256.Signing.PrivateKey().publicKey.x963Representation
        let cases: [(SecureEnclaveSSHKey, SecureEnclaveSSHError)] = [
            (SecureEnclaveSSHKey(representation: Data([1]), publicKey: publicKey, signsWithoutPrompt: false), .keyUnusable),
            (SecureEnclaveSSHKey(representation: Data([1]), publicKey: publicKey), .keyUnreadable),
        ]
        for (key, expected) in cases {
            let credential = ResolvedSSHAuth.Credential.privateKey(
                SSHPrivateKeyCredential(privateKeyPEM: "", secureEnclaveKey: key)
            )
            XCTAssertThrowsError(try SSHAuthenticationMethodFactory.make(username: "test", credential: credential)) {
                XCTAssertEqual($0 as? SecureEnclaveSSHError, expected)
            }
        }
    }
}

/// The sign-in's steps a connection logs (`startup.authSplit`): the wrapped delegates mark when the host key came,
/// when its check ended and when user authentication first asked for an offer, and pass every call on.
final class VoiceMuxSSHAuthenticationMarksTests: XCTestCase {
    func testTheStepsAreTimedFromTheSignInsStart() {
        let marks = VoiceMuxSSHAuthenticationMarks()
        let start: UInt64 = 1_000_000_000
        marks.hostKeyArrived(at: start + 300_000_000)
        marks.hostKeyChecked(at: start + 302_000_000)
        marks.offerAsked(at: start + 310_000_000)
        marks.offerAsked(at: start + 400_000_000)
        let fields = Dictionary(uniqueKeysWithValues: marks.fields(from: start, to: start + 500_000_000))
        XCTAssertEqual(fields["kex_ms"], GhosttyRuntimeTrace.elapsedMilliseconds(from: start, to: start + 300_000_000))
        XCTAssertEqual(fields["hostkey_ms"], GhosttyRuntimeTrace.elapsedMilliseconds(from: 0, to: 2_000_000))
        XCTAssertEqual(fields["userauth_ms"], GhosttyRuntimeTrace.elapsedMilliseconds(from: 0, to: 190_000_000))
        XCTAssertEqual(fields["offers"], "2")
    }

    func testAStepThatDidNotHappenIsLeftOut() {
        let fields = VoiceMuxSSHAuthenticationMarks().fields(from: 0, to: 1)
        XCTAssertEqual(fields.map(\.0), ["offers"])
    }

    func testTheWrappedDelegatesMarkAndPassEveryCallOn() throws {
        let eventLoop = EmbeddedEventLoop()
        let marks = VoiceMuxSSHAuthenticationMarks()
        let server = VoiceMuxSSHAuthenticationMarks.ServerAuth(inner: SSHHostKeyValidator.acceptAnything(), marks: marks)
        let checked = eventLoop.makePromise(of: Void.self)
        server.validateHostKey(
            hostKey: NIOSSHPrivateKey(ed25519Key: .init()).publicKey, validationCompletePromise: checked
        )
        XCTAssertNoThrow(try checked.futureResult.wait())

        let user = VoiceMuxSSHAuthenticationMarks.UserAuth(inner: NoneSSHAuthenticationDelegate(username: "demo"), marks: marks)
        let offer = eventLoop.makePromise(of: NIOSSHUserAuthenticationOffer?.self)
        user.nextAuthenticationType(availableMethods: .all, nextChallengePromise: offer)
        XCTAssertNotNil(try offer.futureResult.wait(), "the wrapped delegate's offer didn't come through")

        let names = marks.fields(from: 0).map(\.0)
        XCTAssertEqual(names, ["kex_ms", "hostkey_ms", "userauth_ms", "offers"])
    }
}
