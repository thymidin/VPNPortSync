import Foundation

/// Talks to Transmission through its RPC interface
/// (Transmission > Settings > Remote > Enable remote access).
final class TransmissionClient: TorrentClient {
    enum Reason {
        case unreachable(String)
        case unauthorized
        case http(Int)
        case rpc(String)
        case badResponse
    }

    /// Carries the client's name: ReTransmission uses the same interface.
    struct Failure: LocalizedError {
        let name: String
        let reason: Reason

        var errorDescription: String? {
            switch reason {
            case .unreachable(let m): return String(localized: "\(name) unreachable (\(m))")
            case .unauthorized: return String(localized: "\(name) refused access: check the remote access username and password")
            case .http(let c): return String(localized: "\(name) answered HTTP \(c)")
            case .rpc(let m): return String(localized: "\(name) error: \(m)")
            case .badResponse: return String(localized: "Unexpected answer from \(name)")
            }
        }
    }

    let name: String
    let canBindInterface = false

    private let rpcURL: URL
    private let username: String
    private let password: String
    private let session: URLSession
    private var sessionID = ""

    init(name: String, baseURL: URL, username: String, password: String) {
        self.name = name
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
            throw Failure(name: name, reason: .unreachable(error.localizedDescription))
        }
        guard let http = response as? HTTPURLResponse else { throw Failure(name: name, reason: .badResponse) }

        switch http.statusCode {
        case 200:
            guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw Failure(name: name, reason: .badResponse)
            }
            let result = object["result"] as? String ?? ""
            guard result == "success" else { throw Failure(name: name, reason: .rpc(result)) }
            return object["arguments"] as? [String: Any] ?? [:]
        case 409:
            // Transmission's CSRF protection: retry with the session id it hands out.
            guard !retried, let id = http.value(forHTTPHeaderField: "X-Transmission-Session-Id") else {
                throw Failure(name: name, reason: .badResponse)
            }
            sessionID = id
            return try await call(method, arguments: arguments, retried: true)
        case 401, 403:
            throw Failure(name: name, reason: .unauthorized)
        default:
            throw Failure(name: name, reason: .http(http.statusCode))
        }
    }
}
