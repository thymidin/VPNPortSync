import Foundation

struct ClientSettings {
    var listenPort: Int?
    var networkInterface: String?
}

/// A torrent client whose listening port can be set remotely.
protocol TorrentClient: AnyObject {
    var name: String { get }
    /// Whether the client can be bound to a network interface remotely.
    var canBindInterface: Bool { get }
    func currentSettings() async throws -> ClientSettings
    func apply(port: Int, networkInterface: String?) async throws
}

enum ClientKind: String, CaseIterable, Identifiable {
    case qbittorrent, transmission

    var id: String { rawValue }

    var label: String {
        switch self {
        case .qbittorrent: return "qBittorrent"
        case .transmission: return "Transmission"
        }
    }

    var defaultURL: String {
        switch self {
        case .qbittorrent: return "http://127.0.0.1:8080"
        case .transmission: return "http://127.0.0.1:9091"
        }
    }
}
