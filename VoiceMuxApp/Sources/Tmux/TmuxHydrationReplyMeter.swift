import Foundation

/// Measures what a pane's hydration (an attach's or a recapture's) brought: the size of each capture tmux answered
/// (history, the saved screen behind an alternate one, the screen, and the pending output `-P` that is fed to the
/// pane's parser after them), the pane's output that arrived while the captures were out, and the first output
/// after them. Sizes and counts only: nothing of the panes' text is kept.
///
/// tmux answers commands in the order they are sent, each in one `%begin` to `%end` (or `%error`) block flagged 1, so
/// the commands the client writes (`noteOutbound`) name the blocks the stream brings back (`scan`).
struct TmuxHydrationReplyMeter {
    enum Part: Equatable { case history, savedScreen, screen, pending }

    /// One capture command, or any other (`nil` part), in the order it was sent.
    struct Command: Equatable {
        let part: Part?
        let pane: TmuxPaneID?
    }

    /// One pane's captures, logged when its pending output (the last of them) is answered. A part not asked for is
    /// -1.
    struct Report: Equatable {
        let pane: TmuxPaneID
        var historyBytes = -1, historyLines = -1
        var savedScreenBytes = -1
        var screenBytes = -1, screenLines = -1
        var pendingBytes = -1
        /// The pane's `%output` lines tmux sent between its first capture's answer and the pending output's.
        var outputLines = 0, outputBytes = 0
        /// From the first capture's answer to the pending output's.
        var spanMilliseconds = 0
    }

    /// The first `%output` line of a pane after its pending output was answered.
    struct FirstOutput: Equatable {
        let pane: TmuxPaneID
        let bytes: Int
        let afterMilliseconds: Int
    }

    private var sent: [Command] = []
    private var sentHead = 0
    private var outboundLine: [UInt8] = []

    private var inReply = false
    private var reply: Command?
    private var replyBytes = 0
    private var replyLines = 0
    private var head: [UInt8] = []
    private var lineBytes = 0

    private var open: [TmuxPaneID: (report: Report, since: ContinuousClock.Instant)] = [:]
    private var awaitingOutput: [TmuxPaneID: ContinuousClock.Instant] = [:]

    private static let headLength = 48
    private static let begin = Array("%begin ".utf8)
    private static let end = Array("%end ".utf8)
    private static let error = Array("%error ".utf8)
    private static let outputPrefixes = [Array("%output %".utf8), Array("%extended-output %".utf8)]
    private static let newline = UInt8(ascii: "\n")

    /// The commands the client wrote, in the order tmux will answer them.
    mutating func noteOutbound(_ data: Data) {
        for byte in data {
            if byte == Self.newline {
                // Latin-1 reads any bytes, so a command with broken UTF-8 still counts and the answers stay in step.
                let line = String(bytes: outboundLine, encoding: .isoLatin1) ?? ""
                outboundLine.removeAll(keepingCapacity: true)
                for command in Self.commands(in: line) { sent.append(Self.command(command)) }
            } else {
                outboundLine.append(byte)
            }
        }
        if sentHead > 256 {
            sent.removeFirst(sentHead)
            sentHead = 0
        }
    }

    /// Reads tmux's stream; returns the hydrations it finished and the first output after each.
    mutating func scan(
        _ data: Data, at now: ContinuousClock.Instant
    ) -> (reports: [Report], firstOutputs: [FirstOutput]) {
        var reports: [Report] = []
        var firstOutputs: [FirstOutput] = []
        data.withUnsafeBytes { bytes in
            for byte in bytes {
                guard byte == Self.newline else {
                    if head.count < Self.headLength { head.append(byte) }
                    lineBytes += 1
                    continue
                }
                endLine(at: now, reports: &reports, firstOutputs: &firstOutputs)
            }
        }
        return (reports, firstOutputs)
    }

    private mutating func endLine(
        at now: ContinuousClock.Instant, reports: inout [Report], firstOutputs: inout [FirstOutput]
    ) {
        defer {
            head.removeAll(keepingCapacity: true)
            lineBytes = 0
        }
        if inReply {
            if head.starts(with: Self.end) {
                inReply = false
                finishReply(at: now, reports: &reports)
            } else if head.starts(with: Self.error) {
                // A failed capture brought nothing to the pane: its part stays unasked. A failed pending capture
                // ends the hydration unlogged, so the pane's later output and next hydration start afresh.
                inReply = false
                if reply?.part == .pending, let pane = reply?.pane { open[pane] = nil }
            } else {
                replyBytes += lineBytes + 1
                replyLines += 1
            }
            return
        }
        if head.starts(with: Self.begin) {
            inReply = true
            replyBytes = 0
            replyLines = 0
            // Flag 1 marks the answer to a command this client sent; any other block answers none of them.
            let fields = (String(bytes: head, encoding: .isoLatin1) ?? "").split(separator: " ")
            reply = fields.count >= 4 && fields[3] == "1" ? nextSent() : nil
            return
        }
        guard let pane = Self.outputPane(head) else { return }
        if var entry = open[pane] {
            entry.report.outputLines += 1
            entry.report.outputBytes += lineBytes + 1
            open[pane] = entry
        } else if let since = awaitingOutput.removeValue(forKey: pane) {
            let after = Self.milliseconds(since, now)
            firstOutputs.append(FirstOutput(pane: pane, bytes: lineBytes + 1, afterMilliseconds: after))
        }
    }

    private mutating func nextSent() -> Command? {
        guard sentHead < sent.count else { return nil }
        defer { sentHead += 1 }
        return sent[sentHead]
    }

    private mutating func finishReply(at now: ContinuousClock.Instant, reports: inout [Report]) {
        guard let reply, let part = reply.part, let pane = reply.pane else { return }
        var entry = open[pane] ?? (Report(pane: pane), now)
        switch part {
        case .history:
            entry.report.historyBytes = replyBytes
            entry.report.historyLines = replyLines
        case .savedScreen:
            entry.report.savedScreenBytes = replyBytes
        case .screen:
            entry.report.screenBytes = replyBytes
            entry.report.screenLines = replyLines
        case .pending:
            entry.report.pendingBytes = replyBytes
            entry.report.spanMilliseconds = Self.milliseconds(entry.since, now)
            open[pane] = nil
            awaitingOutput[pane] = now
            reports.append(entry.report)
            return
        }
        open[pane] = entry
    }

    /// The commands of one line, as tmux separates them: at each `;` outside quotes and not after a backslash, so a
    /// quoted or escaped `;` (a window named "a ; b") stays in its command and each command still takes one reply.
    static func commands(in line: String) -> [String] {
        var commands: [String] = []
        var current = ""
        var quote: Character?
        var escaped = false
        for character in line {
            if escaped {
                escaped = false
            } else if character == "\\", quote != "'" {
                escaped = true
            } else if let open = quote {
                if character == open { quote = nil }
            } else if character == "'" || character == "\"" {
                quote = character
            } else if character == ";" {
                commands.append(current.trimmingCharacters(in: .whitespaces))
                current = ""
                continue
            }
            current.append(character)
        }
        commands.append(current.trimmingCharacters(in: .whitespaces))
        return commands
    }

    /// A capture's part, by its flags as GhosttyKit writes them, and its pane.
    static func command(_ text: String) -> Command {
        guard text.hasPrefix("capture-pane "), let target = text.range(of: " -t %") else {
            return Command(part: nil, pane: nil)
        }
        let digits = text[target.upperBound...].prefix { $0.isNumber }
        let pane = UInt64(digits).map(TmuxPaneID.init(rawValue:))
        let words = Set(text.split(separator: " "))
        let part: Part
        if words.contains("-P") {
            part = .pending
        } else if words.contains("-E") {
            part = .history
        } else if words.contains("-a") {
            part = .savedScreen
        } else {
            part = .screen
        }
        return Command(part: part, pane: pane)
    }

    /// The pane of an `%output %<pane> ` or `%extended-output %<pane> ` line.
    private static func outputPane(_ head: [UInt8]) -> TmuxPaneID? {
        guard let prefix = outputPrefixes.first(where: { head.starts(with: $0) }) else { return nil }
        var value: UInt64 = 0
        var any = false
        for byte in head.dropFirst(prefix.count) {
            guard byte >= UInt8(ascii: "0"), byte <= UInt8(ascii: "9") else { break }
            value = value &* 10 &+ UInt64(byte - UInt8(ascii: "0"))
            any = true
        }
        return any ? TmuxPaneID(rawValue: value) : nil
    }

    private static func milliseconds(_ start: ContinuousClock.Instant, _ end: ContinuousClock.Instant) -> Int {
        let duration = end - start
        return Int(duration.components.seconds * 1000 + duration.components.attoseconds / 1_000_000_000_000_000)
    }
}
