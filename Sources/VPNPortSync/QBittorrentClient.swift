import Foundation

/// Talks to qBittorrent through its Web UI API.
final class QBittorrentClient {
    struct Preferences {
        var listenPort: Int?
        var networkInterface: String?
    }

    enum Failure: LocalizedError {
        case unreachable(String)
        case forbidden
        case loginFailed
        case http(Int)
        case badResponse

        var errorDescription: String? {
            switch self {
            case .unreachable(let m): return String(localized: "qBittorrent unreachable (\(m))")
            case .forbidden: return String(localized: "qBittorrent refused access: enable “Bypass authentication for clients on localhost” or enter your Web UI credentials")
            case .loginFailed: return String(localized: "qBittorrent login failed: check the username and password")
            case .http(let c): return String(localized: "qBittorrent answered HTTP \(c)")
            case .badResponse: return String(localized: "Unexpected answer from qBittorrent")
            }
        }
    }

    let baseURL: URL
    private let username: String
    private let password: String
    private let session: URLSession

    init(baseURL: URL, username: String, password: String) {
        self.baseURL = baseURL
        self.username = username
        self.password = password
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 5
        config.httpCookieAcceptPolicy = .always
        session = URLSession(configuration: config)
    }

    func preferences() async throws -> Preferences {
        let data = try await send(path: "api/v2/app/preferences", form: nil)
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw Failure.badResponse
        }
        return Preferences(
            listenPort: object["listen_port"] as? Int,
            networkInterface: object["current_network_interface"] as? String
        )
    }

    func apply(port: Int, networkInterface: String?) async throws {
        var prefs: [String: Any] = ["listen_port": port, "random_port": false, "upnp": false]
        if let networkInterface { prefs["current_network_interface"] = networkInterface }
        let json = try JSONSerialization.data(withJSONObject: prefs)
        _ = try await send(path: "api/v2/app/setPreferences",
                           form: ["json": String(decoding: json, as: UTF8.self)])
    }

    // MARK: - HTTP

    private func send(path: String, form: [String: String]?, retried: Bool = false) async throws -> Data {
        var request = URLRequest(url: baseURL.appendingPathComponent(path))
        request.setValue(baseURL.absoluteString, forHTTPHeaderField: "Referer")
        if let form {
            request.httpMethod = "POST"
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            request.httpBody = Self.encode(form).data(using: .utf8)
        }

        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw Failure.unreachable(error.localizedDescription)
        }
        guard let http = response as? HTTPURLResponse else { throw Failure.badResponse }

        switch http.statusCode {
        case 200:
            return data
        case 401, 403:
            guard !retried, !username.isEmpty else { throw Failure.forbidden }
            try await login()
            return try await send(path: path, form: form, retried: true)
        default:
            throw Failure.http(http.statusCode)
        }
    }

    private func login() async throws {
        var request = URLRequest(url: baseURL.appendingPathComponent("api/v2/auth/login"))
        request.httpMethod = "POST"
        request.setValue(baseURL.absoluteString, forHTTPHeaderField: "Referer")
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Self.encode(["username": username, "password": password]).data(using: .utf8)
        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw Failure.unreachable(error.localizedDescription)
        }
        let body = String(decoding: data, as: UTF8.self)
        guard (response as? HTTPURLResponse)?.statusCode == 200, body.hasPrefix("Ok") else {
            throw Failure.loginFailed
        }
    }

    private static func encode(_ form: [String: String]) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return form.map { key, value in
            let k = key.addingPercentEncoding(withAllowedCharacters: allowed) ?? key
            let v = value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
            return "\(k)=\(v)"
        }.joined(separator: "&")
    }
}
