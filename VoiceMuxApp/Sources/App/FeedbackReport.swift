import Foundation

/// Whether shake-to-report is offered: Debug builds and TestFlight, never the App Store. TestFlight builds carry a
/// `sandboxReceipt`; App Store builds carry `receipt`.
enum FeedbackReportAvailability {
    static func isAvailable(isDebugBuild: Bool, receiptURL: URL?) -> Bool {
        isDebugBuild || receiptURL?.lastPathComponent == "sandboxReceipt"
    }

    static var current: Bool {
        #if DEBUG
        let isDebugBuild = true
        #else
        let isDebugBuild = false
        #endif
        return isAvailable(isDebugBuild: isDebugBuild, receiptURL: Bundle.main.appStoreReceiptURL)
    }
}

/// Where reports go: the relay's URL and its key, from Info.plist. Without both, shake-to-report is not set up.
struct FeedbackRelayConfiguration: Equatable {
    let url: URL
    let key: String

    static func make(info: [String: Any]?, environment: [String: String]) -> FeedbackRelayConfiguration? {
        var urlText = info?["VoiceMuxFeedbackRelayURL"] as? String
        var key = info?["VoiceMuxFeedbackRelayKey"] as? String
        #if DEBUG
        if let override = environment["VOICEMUX_UI_TESTING_FEEDBACK_RELAY_URL"] { urlText = override }
        if let override = environment["VOICEMUX_UI_TESTING_FEEDBACK_RELAY_KEY"] { key = override }
        #endif
        guard let urlText = urlText?.trimmingCharacters(in: .whitespacesAndNewlines), !urlText.isEmpty,
              let key = key?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty,
              let url = URL(string: urlText),
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              url.host?.isEmpty == false
        else { return nil }
        return FeedbackRelayConfiguration(url: url, key: key)
    }

    static var current: FeedbackRelayConfiguration? {
        make(info: Bundle.main.infoDictionary, environment: VoiceMuxProcessEnvironment.current)
    }
}

/// The relay's request body.
enum FeedbackPayload {
    private struct Body: Encodable {
        let deviceId: String
        let note: String
        let appVersion: String
        let build: String
        let device: String
        let system: String
        let screenshot: String?
        let logs: String?
    }

    /// `logs` is only called when `attachLogs` is on; a nil screenshot leaves the key out.
    static func body(
        note: String,
        screenshotPNG: Data?,
        attachLogs: Bool,
        logs: () -> String,
        header: VoiceMuxLaunchHeader,
        deviceID: String
    ) throws -> Data {
        try JSONEncoder().encode(Body(
            deviceId: deviceID,
            note: note,
            appVersion: header.appVersion,
            build: header.build,
            device: header.deviceModel,
            system: header.systemVersion,
            screenshot: screenshotPNG?.base64EncodedString(),
            logs: attachLogs ? logs() : nil
        ))
    }
}

enum FeedbackRelayError: Error, Equatable {
    case unauthorized
    case rateLimited(retryAfter: Int?)
    case notConfigured
    case rejected(status: Int, message: String?)
    case invalidResponse
}

/// The issue the relay opened.
struct FeedbackRelayReceipt: Equatable, Decodable {
    let issue: URL
    let number: Int
}

struct FeedbackRelayClient {
    let configuration: FeedbackRelayConfiguration
    var session: URLSession = .shared

    func send(_ body: Data) async throws -> FeedbackRelayReceipt {
        var request = URLRequest(url: configuration.url, timeoutInterval: 60)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(configuration.key, forHTTPHeaderField: "X-Relay-Key")
        request.httpBody = body
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw FeedbackRelayError.invalidResponse }
            VoiceMuxLog.info(.app, "feedback relay response", ["status": http.statusCode, "bytes": data.count])
            switch http.statusCode {
            case 200..<300:
                guard let receipt = try? JSONDecoder().decode(FeedbackRelayReceipt.self, from: data) else {
                    throw FeedbackRelayError.invalidResponse
                }
                return receipt
            case 401:
                throw FeedbackRelayError.unauthorized
            case 429:
                throw FeedbackRelayError.rateLimited(retryAfter: http.value(forHTTPHeaderField: "Retry-After").flatMap { Int($0) })
            case 500:
                throw FeedbackRelayError.notConfigured
            default:
                let message = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["error"] as? String
                throw FeedbackRelayError.rejected(status: http.statusCode, message: message)
            }
        } catch {
            VoiceMuxLog.error(.app, "feedback relay send failed", error: error)
            throw error
        }
    }
}

/// The logs a report carries: the relay turns away logs over 2 MB, so a longer export keeps only its newest lines.
enum FeedbackLogTail {
    static let maxBytes = 1_500_000

    /// The end of `text` that fits in `maxBytes` UTF-8 bytes, starting at the beginning of a line. All of `text` when
    /// it fits; empty when its last line alone is too long.
    static func tail(_ text: String, maxBytes: Int = maxBytes) -> String {
        let utf8 = text.utf8
        guard utf8.count > maxBytes else { return text }
        let start = utf8.index(utf8.endIndex, offsetBy: -maxBytes)
        if utf8[utf8.index(before: start)] == UInt8(ascii: "\n") {
            return String(text[start...])
        }
        guard let newline = utf8[start...].firstIndex(of: UInt8(ascii: "\n")) else { return "" }
        return String(text[utf8.index(after: newline)...])
    }
}
