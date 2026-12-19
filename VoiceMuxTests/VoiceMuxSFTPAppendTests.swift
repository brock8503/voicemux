import XCTest
@testable import VoiceMux

final class VoiceMuxSFTPAppendTests: XCTestCase {
    func testAppendCreatesThenGrows() async throws {
        let client = InMemoryVoiceMuxSFTPClient(directories: ["logs"])
        let sftp: any VoiceMuxSFTPUploadClient = client

        let first = try await sftp.appendData(Data("abc".utf8), toFileAtPath: "logs/app.log")
        let second = try await sftp.appendData(Data("defg".utf8), toFileAtPath: "logs/app.log")

        XCTAssertEqual(first, 3)
        XCTAssertEqual(second, 7)
        let text = await client.text(atPath: "logs/app.log")
        XCTAssertEqual(text, "abcdefg")
    }

    func testFileSizeNilWhenMissing() async throws {
        let sftp: any VoiceMuxSFTPUploadClient = InMemoryVoiceMuxSFTPClient(directories: ["logs"])

        let missing = try await sftp.fileSize(atPath: "logs/app.log")
        XCTAssertNil(missing)

        _ = try await sftp.appendData(Data("abcde".utf8), toFileAtPath: "logs/app.log")
        let size = try await sftp.fileSize(atPath: "logs/app.log")
        XCTAssertEqual(size, 5)
    }

    func testAppendWithoutItsDirectoryFails() async {
        let sftp: any VoiceMuxSFTPUploadClient = InMemoryVoiceMuxSFTPClient()

        do {
            _ = try await sftp.appendData(Data("abc".utf8), toFileAtPath: "logs/app.log")
            XCTFail("an append into a missing directory should fail")
        } catch {
            XCTAssertEqual(error as? InMemoryVoiceMuxSFTPClient.Failure, .noSuchFile)
        }
    }
}
