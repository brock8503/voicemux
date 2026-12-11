import XCTest
@testable import VoiceMux

/// An RSA or ECDSA key whose private block doesn't match its public key is refused, as a mismatched Ed25519 key is
/// (see `SSHPrivateKeyInspectorTests`).
final class SSHPrivateKeyMismatchTests: XCTestCase {
    func testTheKeysAsGivenAreAccepted() throws {
        XCTAssertNoThrow(try SSHPrivateKeyInspector.inspect(SSHPrivateKeyInspectorTests.rsaKey))
        XCTAssertNoThrow(try SSHPrivateKeyInspector.inspect(SSHPrivateKeyInspectorTests.ecdsaP256Key))
    }

    func testAnRSAModulusThatDoesNotMatchIsRefused() {
        assertRefused(SSHPrivateKeyInspectorTests.rsaKey) { block, offset in
            Self.skipSSHString(in: block, offset: &offset)
            offset += 4 + 2
        }
    }

    func testAnRSAExponentThatDoesNotMatchIsRefused() {
        // The private block holds the modulus, then the exponent.
        assertRefused(SSHPrivateKeyInspectorTests.rsaKey) { block, offset in
            Self.skipSSHString(in: block, offset: &offset)
            offset += 4
        }
    }

    func testAnECDSACurveThatDoesNotMatchIsRefused() {
        assertRefused(SSHPrivateKeyInspectorTests.ecdsaP256Key) { _, offset in
            offset += 4 + 2
        }
    }

    func testAnECDSAPointThatDoesNotMatchIsRefused() {
        assertRefused(SSHPrivateKeyInspectorTests.ecdsaP256Key) { block, offset in
            Self.skipSSHString(in: block, offset: &offset)
            offset += 4 + 5
        }
    }

    /// Flips one byte of `pem`'s private block, at the offset `locate` moves to from just after the key type.
    private func assertRefused(
        _ pem: String, line: UInt = #line, locate: (Data, inout Int) -> Void
    ) {
        let changed = Self.privateKeyPEM(pem) { payload in
            Self.mutatePrivateBlock(in: &payload) { block in
                var offset = 8
                Self.skipSSHString(in: block, offset: &offset)
                locate(block, &offset)
                block[offset] ^= 0x01
            }
        }
        XCTAssertThrowsError(try SSHPrivateKeyInspector.inspect(changed), line: line) { error in
            XCTAssertEqual(error as? SSHPrivateKeyInspectionError, .invalidOpenSSHPrivateKey, line: line)
        }
    }

    // MARK: The key format, as SSHPrivateKeyInspectorTests reads it

    private static func privateKeyPEM(_ pem: String, mutate: (inout Data) -> Void) -> String {
        let lines = pem.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard var payload = Data(base64Encoded: lines.dropFirst().dropLast().joined()) else {
            XCTFail("the key isn't base64")
            return pem
        }
        mutate(&payload)
        let base64 = payload.base64EncodedString()
        var wrapped: [String] = []
        var start = base64.startIndex
        while start < base64.endIndex {
            let end = base64.index(start, offsetBy: 70, limitedBy: base64.endIndex) ?? base64.endIndex
            wrapped.append(String(base64[start..<end]))
            start = end
        }
        return "-----BEGIN OPENSSH PRIVATE KEY-----\n" + wrapped.joined(separator: "\n")
            + "\n-----END OPENSSH PRIVATE KEY-----"
    }

    private static func mutatePrivateBlock(in payload: inout Data, mutate: (inout Data) -> Void) {
        var offset = "openssh-key-v1\0".utf8.count
        for _ in 0..<3 { skipSSHString(in: payload, offset: &offset) }
        offset += 4
        skipSSHString(in: payload, offset: &offset)
        let lengthOffset = offset
        let length = Int(readUInt32(in: payload, offset: offset))
        let blockStart = offset + 4
        let blockEnd = blockStart + length
        var block = payload.subdata(in: blockStart..<blockEnd)
        mutate(&block)
        var rebuilt = payload.subdata(in: 0..<lengthOffset)
        for shift in [24, 16, 8, 0] { rebuilt.append(UInt8((UInt32(block.count) >> UInt32(shift)) & 0xff)) }
        rebuilt.append(block)
        rebuilt.append(payload.subdata(in: blockEnd..<payload.count))
        payload = rebuilt
    }

    private static func skipSSHString(in data: Data, offset: inout Int) {
        offset += 4 + Int(readUInt32(in: data, offset: offset))
    }

    private static func readUInt32(in data: Data, offset: Int) -> UInt32 {
        data[offset..<(offset + 4)].reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
    }
}
