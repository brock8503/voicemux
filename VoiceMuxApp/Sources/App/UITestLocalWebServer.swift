#if DEBUG || VOICEMUX_LIVE_UI_TESTING
import Foundation
import Network

/// For UI tests: a web server on the phone's own 127.0.0.1 that a preview's localhost forward lands on, as an SSH
/// forward to a server's localhost does. Every request gets the same page, one with a title and no background of its
/// own, as a plain `index.html` has.
final class UITestLocalWebServer: @unchecked Sendable {
    static let title = "Local test page"
    static let page = """
    <!doctype html>
    <html><head><meta name="viewport" content="width=device-width"><title>\(title)</title></head>
    <body><h1>Hello from a local HTML file</h1><p>Rendered preview.</p></body></html>
    """

    private let listener: NWListener
    private let queue = DispatchQueue(label: "voicemux.uitest.localweb")

    /// Starts listening on a free port, which it returns once it has one.
    static func start() async throws -> (server: UITestLocalWebServer, port: Int) {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: .any)
        let server = UITestLocalWebServer(listener: try NWListener(using: parameters))
        let port = try await server.listen()
        return (server, port)
    }

    private init(listener: NWListener) {
        self.listener = listener
    }

    private func listen() async throws -> Int {
        listener.newConnectionHandler = { [queue] connection in
            connection.start(queue: queue)
            Self.answer(connection)
        }
        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Int, any Error>) in
            let once = ResumeOnce(continuation)
            listener.stateUpdateHandler = { [listener] state in
                switch state {
                case .ready:
                    once.resume(with: .success(Int(listener.port?.rawValue ?? 0)))
                case .failed(let error):
                    VoiceMuxLog.error(.app, "uiTestLocalWeb.listenFailed", error: error)
                    once.resume(with: .failure(error))
                default:
                    break
                }
            }
            listener.start(queue: queue)
        }
    }

    private final class ResumeOnce: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<Int, any Error>?
        init(_ continuation: CheckedContinuation<Int, any Error>) { self.continuation = continuation }
        func resume(with result: Result<Int, any Error>) {
            let pending: CheckedContinuation<Int, any Error>? = lock.withLock {
                defer { continuation = nil }
                return continuation
            }
            pending?.resume(with: result)
        }
    }

    /// Reads the request's head and answers with the page, then closes.
    private static func answer(_ connection: NWConnection) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { _, _, _, error in
            if let error {
                VoiceMuxLog.error(.app, "uiTestLocalWeb.readFailed", error: error)
                connection.cancel()
                return
            }
            let body = Data(page.utf8)
            let head = "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\n"
                + "Content-Length: \(body.count)\r\nConnection: close\r\n\r\n"
            connection.send(content: Data(head.utf8) + body, completion: .contentProcessed { _ in
                connection.cancel()
            })
        }
    }

    func stop() {
        listener.cancel()
    }
}
#endif
