import Foundation
import AppKit

/// A client's settings, read and written by the app while the client is closed.
protocol LocalClientConfig {
    var kind: ClientKind { get }
    /// Current values, or nil if the settings can't be found.
    func read() -> ClientSettings?
    /// Writes the port (and interface when supported). Never called while the client runs.
    func write(port: Int, interface: String?) -> Bool
}

extension LocalClientConfig {
    var name: String { kind.label }

    var runningApplication: NSRunningApplication? {
        NSRunningApplication.runningApplications(withBundleIdentifier: kind.bundleIdentifier).first
    }

    var isRunning: Bool { runningApplication != nil }
}

// MARK: - qBittorrent

/// qBittorrent reads ~/.config/qBittorrent/qBittorrent.ini (Qt IniFormat) at
/// launch and rewrites it when it quits, so the file is only touched while
/// qBittorrent is closed.
struct QBittorrentConfig: LocalClientConfig {
    let kind = ClientKind.qbittorrent

    static var fileURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/qBittorrent/qBittorrent.ini")
    }

    func read() -> ClientSettings? {
        guard let text = try? String(contentsOf: Self.fileURL, encoding: .utf8) else { return nil }
        var values = ClientSettings()
        var inSection = false
        for line in text.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("[") {
                inSection = trimmed == "[BitTorrent]"
                continue
            }
            guard inSection, let eq = trimmed.firstIndex(of: "=") else { continue }
            let key = String(trimmed[..<eq])
            let value = String(trimmed[trimmed.index(after: eq)...])
            if key == #"Session\Port"# { values.listenPort = Int(value) }
            if key == #"Session\Interface"# { values.networkInterface = value }
        }
        return values
    }

    func write(port: Int, interface: String?) -> Bool {
        guard !isRunning, let text = try? String(contentsOf: Self.fileURL, encoding: .utf8) else { return false }
        var lines = text.components(separatedBy: "\n")
        Self.upsert(&lines, section: "BitTorrent", key: #"Session\Port"#, value: String(port))
        if let interface {
            Self.upsert(&lines, section: "BitTorrent", key: #"Session\Interface"#, value: interface)
            Self.upsert(&lines, section: "BitTorrent", key: #"Session\InterfaceName"#, value: interface)
        }
        // No "are you sure you want to quit?" dialog, so the app can restart
        // qBittorrent by itself when the port changes.
        Self.upsert(&lines, section: "Preferences", key: #"General\ExitConfirm"#, value: "false")
        do {
            try lines.joined(separator: "\n").write(to: Self.fileURL, atomically: true, encoding: .utf8)
            return true
        } catch {
            return false
        }
    }

    /// Sets `key=value` in `[section]`, adding the section or the key if needed.
    private static func upsert(_ lines: inout [String], section: String, key: String, value: String) {
        let header = "[\(section)]"
        var start: Int?
        var end = lines.count
        for (i, line) in lines.enumerated() {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("[") else { continue }
            if trimmed == header {
                start = i
            } else if start != nil {
                end = i
                break
            }
        }
        if start == nil {
            if lines.last?.isEmpty == false { lines.append("") }
            lines.append(header)
            start = lines.count - 1
            end = lines.count
        }
        let prefix = key + "="
        if let index = lines[(start! + 1)..<end].firstIndex(where: { $0.hasPrefix(prefix) }) {
            lines[index] = prefix + value
            return
        }
        var insertAt = end
        while insertAt - 1 > start!, lines[insertAt - 1].trimmingCharacters(in: .whitespaces).isEmpty {
            insertAt -= 1
        }
        lines.insert(prefix + value, at: insertAt)
    }
}

// MARK: - Transmission and ReTransmission

/// The macOS apps keep their peer port in their preferences domain
/// (key BindPort), read at launch.
struct TransmissionPreferences: LocalClientConfig {
    let kind: ClientKind

    private var domain: CFString { kind.bundleIdentifier as CFString }

    func read() -> ClientSettings? {
        CFPreferencesAppSynchronize(domain)
        let value = CFPreferencesCopyAppValue("BindPort" as CFString, domain)
        return ClientSettings(listenPort: (value as? NSNumber)?.intValue, networkInterface: nil)
    }

    func write(port: Int, interface: String?) -> Bool {
        guard !isRunning else { return false }
        CFPreferencesSetAppValue("BindPort" as CFString, NSNumber(value: port), domain)
        CFPreferencesSetAppValue("RandomPort" as CFString, kCFBooleanFalse, domain)
        CFPreferencesSetAppValue("NatTraversal" as CFString, kCFBooleanFalse, domain)
        return CFPreferencesAppSynchronize(domain)
    }
}
