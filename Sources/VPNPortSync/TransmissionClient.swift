import Foundation

/// Talks to Transmission through its RPC interface
/// (Transmission > Settings > Remote > Enable remote access).
final class TransmissionClient: TorrentClient {
    enum Failure: LocalizedError {
        case unreachable(String)
        case unauthorized
        case http(Int)
        case rpc(String)
        case badResponse

        var errorDescription: String? {
            switch self {
            case .unreachable(let m): return String(localized: "Transmission unreachable (\(m))")
            case .unauthorized: return String(localized: "Transmission refused access: check the remote access username and password")
            case .http(let c): return String(localized: "Transmission answered HTTP \(c)")
            case .rpc(let m): return String(localized: "Transmission error: \(m)")
            case .badResponse: return String(localized: "Unexpected answer from Transmission")
            }
        }
    }

    let name = "Transmission"
    let canBindInterface = false

    private let rpcURL: URL
    private let username: String
    private let password: String
    private let session: URLSession
    private var sessionID = ""

    init(baseURL: URL, username: String, password: String) {
        rpcURL = baseURL.path.hasSuffix("/rpc") ? baseURL : baseURL.appendingPathComponent("transmission/rpc")
        self.username = username
        self.password = password
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 5
        session = URLSession(configuration: config)
    }

    func currentSettings() async throws -> ClientSettings {
        let args = try await call("session-get", arguments: ["fields": ["peer-port"]])
        return ClientSettings(listenPort: args["peer-port"] as? Int, networkInterface: nil)
    }

    func apply(port: Int, networkInterface: String?) async throws {
        _ = try await call("session-set", arguments: [
            "peer-port": port,
            "peer-port-random-on-start": false,
            "port-forwarding-enabled": false
        ])
    }

    // MARK: - RPC

    private func call(_ method: String, arguments: [String: Any], retried: Bool = false) async throws -> [String: Any] {
        var request = URLRequest(url: rpcURL)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(sessionID, forHTTPHeaderField: "X-Transmission-Session-Id")
        if !username.isEmpty {
            let token = Data("\(username):\(password)".utf8).base64EncodedString()
            request.setValue("Basic \(token)", forHTTPHeaderField: "Authorization")
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: ["method": method, "arguments": arguments])

        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw Failure.unreachable(error.localizedDescription)
        }
        guard let http = response as? HTTPURLResponse else { throw Failure.badResponse }

        switch http.statusCode {
        case 200:
            guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw Failure.badResponse
            }
            let result = object["result"] as? String ?? ""
            guard result == "success" else { throw Failure.rpc(result) }
            return object["arguments"] as? [String: Any] ?? [:]
        case 409:
            // Transmission's CSRF protection: retry with the session id it hands out.
            guard !retried, let id = http.value(forHTTPHeaderField: "X-Transmission-Session-Id") else {
                throw Failure.badResponse
            }
            sessionID = id
            return try await call(method, arguments: arguments, retried: true)
        case 401, 403:
            throw Failure.unauthorized
        default:
            throw Failure.http(http.statusCode)
        }
    }
}
