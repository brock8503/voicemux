import Foundation

/// Reads and writes the fields of an OpenSSH key payload: big-endian lengths and length-prefixed strings.
struct SSHPrivateKeyPayloadReader {
    private let data: Data
    private var offset = 0

    init(data: Data) {
        self.data = data
    }

    mutating func readUInt32() throws -> UInt32 {
        guard offset + 4 <= data.count else {
            throw SSHPrivateKeyInspectionError.invalidOpenSSHPrivateKey
        }

        let value = data[offset..<(offset + 4)].reduce(UInt32(0)) { result, byte in
            (result << 8) | UInt32(byte)
        }
        offset += 4
        return value
    }

    mutating func readSSHString() throws -> String {
        let stringData = try readSSHStringData()
        guard let string = String(data: stringData, encoding: .utf8) else {
            throw SSHPrivateKeyInspectionError.invalidOpenSSHPrivateKey
        }
        return string
    }

    mutating func readSSHStringData() throws -> Data {
        let length = Int(try readUInt32())
        return try readBytes(count: length)
    }

    mutating func readBytes(count: Int) throws -> Data {
        guard count >= 0, offset + count <= data.count else {
            throw SSHPrivateKeyInspectionError.invalidOpenSSHPrivateKey
        }

        let bytes = data[offset..<(offset + count)]
        offset += count
        return Data(bytes)
    }

    mutating func readRemainingBytes() throws -> Data {
        try readBytes(count: data.count - offset)
    }

    var isAtEnd: Bool {
        offset == data.count
    }
}

struct SSHPrivateKeyPayloadWriter {
    private(set) var data = Data()

    mutating func writeUInt32(_ value: UInt32) {
        data.append(UInt8((value >> 24) & 0xff))
        data.append(UInt8((value >> 16) & 0xff))
        data.append(UInt8((value >> 8) & 0xff))
        data.append(UInt8(value & 0xff))
    }

    mutating func writeSSHString(_ string: String) {
        writeSSHString(Data(string.utf8))
    }

    mutating func writeSSHString(_ bytes: Data) {
        writeUInt32(UInt32(bytes.count))
        data.append(bytes)
    }

    mutating func writeBytes(_ bytes: Data) {
        data.append(bytes)
    }

    mutating func writePadding(blockSize: Int) {
        var paddingByte: UInt8 = 1
        repeat {
            data.append(paddingByte)
            paddingByte &+= 1
        } while data.count % blockSize != 0
    }
}
