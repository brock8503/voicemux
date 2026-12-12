import Foundation

/// One request to the ElevenLabs API, as the tool sync and the agent editor send it. The key goes only into the
/// `xi-api-key` header, and only to `api.elevenlabs.io`: a path that would lead anywhere else is refused, and the
/// app's `HTTP` refuses redirects. A failure names the step and the HTTP status, never a body.
struct ElevenLabsAPI: Sendable {
    let http: any ElevenLabsToolSync.HTTP

    func send(
        _ step: ElevenLabsToolSync.Step,
        _ method: String,
        _ path: String,
        _ apiKey: String,
        body: JSONValue? = nil
    ) async throws -> Data {
        let base = ElevenLabsToolSync.apiBase
        guard let url = URL(string: path, relativeTo: base)?.absoluteURL, url.host == base.host else {
            throw ElevenLabsToolSync.Failure.unreadable(step)
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: 30)
        request.httpMethod = method
        request.setValue(apiKey, forHTTPHeaderField: "xi-api-key")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = body.jsonData
        }
        let data: Data
        let response: HTTPURLResponse
        do {
            (data, response) = try await http.send(request)
        } catch let error as URLError {
            throw ElevenLabsToolSync.Failure.network(step, error.code)
        } catch let failure as ElevenLabsToolSync.Failure {
            throw failure
        } catch {
            throw ElevenLabsToolSync.Failure.network(step, .unknown)
        }
        guard (200..<300).contains(response.statusCode) else {
            throw ElevenLabsToolSync.Failure.http(step, status: response.statusCode)
        }
        return data
    }

    /// The answer as a JSON object; an empty answer is an empty object.
    static func object(_ step: ElevenLabsToolSync.Step, _ data: Data) throws -> [String: JSONValue] {
        guard !data.isEmpty else { return [:] }
        guard case .object(let object) = try? JSONDecoder().decode(JSONValue.self, from: data) else {
            throw ElevenLabsToolSync.Failure.unreadable(step)
        }
        return object
    }
}
