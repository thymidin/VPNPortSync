import Foundation

struct ClientSettings {
    var listenPort: Int?
    var networkInterface: String?
}

/// A torrent client whose listening port can be set remotely (Web UI / RPC).
protocol TorrentClient: AnyObject {
    var name: String { get }
    /// Whether the client can be bound to a network interface remotely.
    var canBindInterface: Bool { get }
    func currentSettings() async throws -> ClientSettings
    func apply(port: Int, networkInterface: String?) async throws
}

enum ClientKind: String, CaseIterable, Identifiable {
    case qbittorrent, transmission, retransmission

    var id: String { rawValue }

    var label: String {
        switch self {
        case .qbittorrent: return "qBittorrent"
        case .transmission: return "Transmission"
        case .retransmission: return "ReTransmission"
        }
    }

    var bundleIdentifier: String {
        switch self {
        case .qbittorrent: return "org.qbittorrent.qBittorrent"
        case .transmission: return "org.m0k.transmission"
        case .retransmission: return "org.retransmission.retransmission"
        }
    }

    /// Only qBittorrent can be bound to a network interface.
    var canBindInterface: Bool { self == .qbittorrent }

    /// Access to the client's own settings, used while it is closed.
    var localConfig: LocalClientConfig {
        switch self {
        case .qbittorrent: return QBittorrentConfig()
        case .transmission, .retransmission: return TransmissionPreferences(kind: self)
        }
    }
}

/// How the app talks to the client.
enum ControlMode: String, CaseIterable, Identifiable {
    /// Writes the client's settings while it is closed, and restarts it when
    /// the port changes while it runs. Needs nothing enabled in the client.
    case settingsFile
    /// Changes the port live through the Web UI (qBittorrent) or remote access (Transmission).
    case webUI

    var id: String { rawValue }

    var label: String {
        switch self {
        case .settingsFile: return String(localized: "Settings file (no Web UI needed)")
        case .webUI: return String(localized: "Web UI / remote access (live, no restart)")
        }
    }
}
