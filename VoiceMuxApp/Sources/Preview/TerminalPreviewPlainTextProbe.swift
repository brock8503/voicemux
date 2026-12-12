import Foundation

final class LockedPlainTextProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var probe: ExtensionlessPlainTextProbe?

    init(enabled: Bool) {
        self.probe = enabled ? ExtensionlessPlainTextProbe() : nil
    }

    func consume(_ data: Data) {
        lock.withLock { probe?.consume(data) }
    }

    var value: ExtensionlessPlainTextProbe? {
        lock.withLock { probe }
    }
}

struct ExtensionlessPlainTextProbe: Sendable {
    private var continuationByteCount = 0
    private var nextContinuationRange: ClosedRange<UInt8> = 0x80...0xBF
    private var valid = true

    var isPlainText: Bool {
        valid && continuationByteCount == 0
    }

    mutating func consume(_ data: Data) {
        guard valid else { return }

        for byte in data {
            if continuationByteCount > 0 {
                guard nextContinuationRange.contains(byte) else {
                    valid = false
                    return
                }
                continuationByteCount -= 1
                nextContinuationRange = 0x80...0xBF
                continue
            }

            guard consumeLeadByte(byte) else { return }
        }
    }

    /// Takes a byte that starts a character; returns false, marking the data invalid, when it can't start one.
    private mutating func consumeLeadByte(_ byte: UInt8) -> Bool {
        switch byte {
        case 0x00...0x08, 0x0B, 0x0E...0x1F, 0x7F:
            valid = false
            return false
        case 0x00...0x7F:
            return true
        case 0xC2...0xDF:
            beginSequence(continuationBytes: 1)
        case 0xE0:
            beginSequence(continuationBytes: 2, firstByteRange: 0xA0...0xBF)
        case 0xE1...0xEC, 0xEE...0xEF:
            beginSequence(continuationBytes: 2)
        case 0xED:
            beginSequence(continuationBytes: 2, firstByteRange: 0x80...0x9F)
        case 0xF0:
            beginSequence(continuationBytes: 3, firstByteRange: 0x90...0xBF)
        case 0xF1...0xF3:
            beginSequence(continuationBytes: 3)
        case 0xF4:
            beginSequence(continuationBytes: 3, firstByteRange: 0x80...0x8F)
        default:
            valid = false
            return false
        }
        return true
    }

    private mutating func beginSequence(
        continuationBytes: Int,
        firstByteRange: ClosedRange<UInt8> = 0x80...0xBF
    ) {
        continuationByteCount = continuationBytes
        nextContinuationRange = firstByteRange
    }
}
