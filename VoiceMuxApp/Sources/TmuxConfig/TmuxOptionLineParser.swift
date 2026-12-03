import Foundation

/// Reads the `@voicemux-*` options out of a `tmux show-options -g` reply and
/// undoes tmux's quoting once. This follows the plugin's `lib/unescape.awk`,
/// which was checked against tmux 3.6a, except that a newline inside a value
/// stays a newline.
enum TmuxOptionLineParser {
    private static let prefix = "@voicemux-"
    private static let reservedNames: Set<String> = [
        "@voicemux-zoom-owner", "@voicemux-zoom-choice", "@voicemux-rev",
    ]
    private static let reservedPrefix = "@voicemux-state-"

    static func voiceMuxOptions(fromShowOptionsReply reply: String) -> [String: String] {
        var options: [String: String] = [:]
        for line in reply.split(separator: "\n", omittingEmptySubsequences: true) {
            guard line.hasPrefix(prefix) else { continue }
            let name: String
            let rawValue: Substring
            if let space = line.firstIndex(of: " ") {
                name = String(line[..<space])
                rawValue = line[line.index(after: space)...]
            } else {
                name = String(line)
                rawValue = ""
            }
            if reservedNames.contains(name) || name.hasPrefix(reservedPrefix) { continue }
            options[name] = unescape(rawValue)
        }
        return options
    }

    /// Strips one pair of matching outer quotes (double or single), then decodes
    /// the vis(3) style escapes tmux writes inside every form.
    private static func unescape(_ raw: Substring) -> String {
        var bytes = Array(raw.utf8)
        if bytes.count >= 2, let q = bytes.first, q == 0x22 || q == 0x27, bytes.last == q {
            bytes = Array(bytes[1..<(bytes.count - 1)])
        }
        guard bytes.contains(0x5C) else { return String(decoding: bytes, as: UTF8.self) }
        var out: [UInt8] = []
        out.reserveCapacity(bytes.count)
        var i = 0
        while i < bytes.count {
            let c = bytes[i]
            if c != 0x5C || i == bytes.count - 1 {
                out.append(c)
                i += 1
                continue
            }
            i += 1
            let e = bytes[i]
            if i + 2 < bytes.count, isOctal(e), isOctal(bytes[i + 1]), isOctal(bytes[i + 2]) {
                let value = Int(e - 0x30) * 64 + Int(bytes[i + 1] - 0x30) * 8 + Int(bytes[i + 2] - 0x30)
                out.append(UInt8(truncatingIfNeeded: value))
                i += 3
                continue
            }
            switch e {
            case UInt8(ascii: "t"): out.append(0x09)
            case UInt8(ascii: "n"): out.append(0x0A)
            case UInt8(ascii: "r"): out.append(0x0D)
            case UInt8(ascii: "a"): out.append(0x07)
            case UInt8(ascii: "b"): out.append(0x08)
            case UInt8(ascii: "f"): out.append(0x0C)
            case UInt8(ascii: "v"): out.append(0x0B)
            case UInt8(ascii: "e"), UInt8(ascii: "E"): out.append(0x1B)
            case UInt8(ascii: "s"): out.append(0x20)
            default: out.append(e)
            }
            i += 1
        }
        return String(decoding: out, as: UTF8.self)
    }

    private static func isOctal(_ b: UInt8) -> Bool {
        b >= 0x30 && b <= 0x37
    }
}
