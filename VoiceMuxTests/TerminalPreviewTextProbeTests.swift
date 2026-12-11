import XCTest
@testable import VoiceMux

/// `TerminalPreviewTextProbe` calls bytes text when they are valid UTF-8 with no control characters but tab, line
/// feed, form feed, carriage return and escape, however the bytes are split into reads.
final class TerminalPreviewTextProbeTests: XCTestCase {
    private func probe(_ chunks: [[UInt8]]) -> Bool {
        var probe = TerminalPreviewTextProbe()
        for chunk in chunks { probe.consume(Data(chunk)) }
        return probe.isText
    }

    /// Foundation's UTF-8 decoding, and the control characters a preview allows.
    private func expected(_ bytes: [UInt8]) -> Bool {
        guard let text = String(bytes: bytes, encoding: .utf8) else { return false }
        let allowed: Set<UInt32> = [0x09, 0x0A, 0x0C, 0x0D, 0x1B]
        return text.unicodeScalars.allSatisfy { $0.value >= 0x20 && $0.value != 0x7F || allowed.contains($0.value) }
    }

    func testEdgeCases() {
        let cases: [[UInt8]] = [
            [], Array("plain\ttext\r\n\u{0C}\u{1B}[31m".utf8), [0x00], [0x07], [0x7F], [0x1F],
            [0xC2, 0x80], [0xC1, 0xBF], [0xC2], [0xDF, 0xBF], [0xC2, 0xC0],
            [0xE0, 0xA0, 0x80], [0xE0, 0x9F, 0xBF], [0xE1, 0x80, 0x80], [0xEC, 0xBF, 0xBF],
            [0xED, 0x9F, 0xBF], [0xED, 0xA0, 0x80], [0xEE, 0x80, 0x80], [0xEF, 0xBF, 0xBF],
            [0xF0, 0x90, 0x80, 0x80], [0xF0, 0x8F, 0xBF, 0xBF], [0xF3, 0xBF, 0xBF, 0xBF],
            [0xF4, 0x8F, 0xBF, 0xBF], [0xF4, 0x90, 0x80, 0x80], [0xF5, 0x80, 0x80, 0x80], [0xFF], [0x80],
            [0xE2, 0x82], Array("é".utf8), Array("🙂 ok".utf8), [0xC2, 0x85], [0xEF, 0xBB, 0xBF, 0x41]
        ]
        for bytes in cases {
            XCTAssertEqual(probe([bytes]), expected(bytes), "\(bytes)")
        }
    }

    func testSeededRandomBytesWholeAndSplitMatchTheReference() {
        var generator = SeededGenerator(seed: 0x5EED)
        let interesting: [UInt8] = [0x09, 0x0A, 0x1B, 0x20, 0x41, 0x7E, 0x7F, 0x80, 0x8F, 0x90, 0x9F, 0xA0, 0xBF, 0xC0,
                                    0xC2, 0xDF, 0xE0, 0xE1, 0xED, 0xEE, 0xF0, 0xF3, 0xF4, 0xF5, 0x00]
        for _ in 0..<4000 {
            let count = Int.random(in: 1...6, using: &generator)
            let bytes = (0..<count).map { _ in interesting.randomElement(using: &generator) ?? 0 }
            let cut = Int.random(in: 0...count, using: &generator)
            let want = expected(bytes)
            XCTAssertEqual(probe([bytes]), want, "\(bytes)")
            XCTAssertEqual(probe([Array(bytes[..<cut]), Array(bytes[cut...])]), want, "\(bytes) split at \(cut)")
        }
    }

    func testOnceInvalidLaterBytesDontRescueIt() {
        XCTAssertFalse(probe([[0x00], Array("text".utf8)]))
        XCTAssertFalse(probe([[0xC2], [0x41]]))
    }
}

/// A small deterministic generator (SplitMix64), so the random cases are the same on every run.
private struct SeededGenerator: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return value ^ (value >> 31)
    }
}
