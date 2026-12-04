import Foundation
@testable import VoiceMux

/// A tmux control-mode server for root-model tests: it sends the UI tests' attach transcript, then
/// answers every later command line, in order, with the reply `respond` gives it. Every line the
/// client writes is kept, so a test can check what was sent and in what order.
actor ScriptedTmuxServerTransport: TmuxControlTransport {
    enum Reply: Sendable {
        case body(String)
        case error(String)
        /// tmux exits without answering, as it does after killing the session its client is in.
        case exit
        /// The connection drops without an answer, as when the network goes; tmux and the session go on.
        case drop
    }

    nonisolated let receivedBytes: AsyncThrowingStream<Data, Error>

    private let continuation: AsyncThrowingStream<Data, Error>.Continuation
    private let respond: @Sendable (String) -> Reply
    /// The commands the transcript already answers: everything the attach sends.
    private var transcriptAnswers = 9
    private var nextCommandNumber = 11
    private var started = false
    private var pending = ""
    private(set) var lines: [String] = []

    private let sessionName: String

    /// The transcript attaches to `sessionName`.
    init(sessionName: String = "main", respond: @escaping @Sendable (String) -> Reply = { _ in .body("") }) {
        self.sessionName = sessionName
        self.respond = respond
        var captured: AsyncThrowingStream<Data, Error>.Continuation?
        receivedBytes = AsyncThrowingStream { captured = $0 }
        continuation = captured!
    }

    func start(initialViewport: TmuxControlViewport?) async throws {
        guard !started else { return }
        started = true
        let transcript = String(decoding: VoiceMuxAppDependencies.uiTestingTmuxTranscript(), as: UTF8.self)
            .replacingOccurrences(of: "%session-changed $42 main\n", with: "%session-changed $42 \(sessionName)\n")
        continuation.yield(Data(transcript.utf8))
    }

    func send(_ data: Data) async throws {
        pending += String(decoding: data, as: UTF8.self)
        while let newline = pending.firstIndex(of: "\n") {
            let line = String(pending[..<newline])
            pending = String(pending[pending.index(after: newline)...])
            lines.append(line)
            if line == TmuxControlClientExit.command {
                continuation.finish()
                return
            }
            if transcriptAnswers > 0 {
                transcriptAnswers -= Self.commandCount(line)
                continue
            }
            answer(line)
        }
    }

    func close(disposition: TmuxControlTransportCloseDisposition) async {
        continuation.finish()
    }

    private func answer(_ line: String) {
        // tmux answers each command of a `;` list with its own block.
        let commands = Self.commandCount(line)
        for index in 0..<commands {
            let number = nextCommandNumber
            nextCommandNumber += 1
            let reply = index == 0 ? respond(line) : .body("")
            switch reply {
            case .body(let body):
                let text = body.isEmpty || body.hasSuffix("\n") ? body : body + "\n"
                continuation.yield(Data("%begin \(number) \(number) 1\n\(text)%end \(number) \(number) 1\n".utf8))
            case .error(let message):
                continuation.yield(Data("%begin \(number) \(number) 1\n\(message)\n%error \(number) \(number) 1\n".utf8))
            case .exit:
                continuation.yield(Data("%exit\n".utf8))
                continuation.finish()
                return
            case .drop:
                continuation.finish(throwing: URLError(.networkConnectionLost))
                return
            }
        }
    }

    /// How many commands tmux reads in `line`: one, plus one for each `;` outside quotes.
    private static func commandCount(_ line: String) -> Int {
        var count = 1
        var quote: Character?
        var escaped = false
        for character in line {
            if escaped { escaped = false; continue }
            switch (quote, character) {
            case (nil, "\\"), ("\"", "\\"): escaped = true
            case (nil, "'"), (nil, "\""): quote = character
            case ("'", "'"), ("\"", "\""): quote = nil
            case (nil, ";"): count += 1
            default: break
            }
        }
        return count
    }
}
