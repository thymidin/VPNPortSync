import Foundation
import AppKit

/// Prepares qBittorrent's configuration file while qBittorrent is closed, so it
/// starts directly with the VPN's port and interface. qBittorrent reads
/// ~/.config/qBittorrent/qBittorrent.ini (Qt IniFormat) at launch and rewrites
/// it when it quits, so the file is only touched when it is not running.
enum QBittorrentConfig {
    static let bundleIdentifier = "org.qbittorrent.qBittorrent"

    static var fileURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/qBittorrent/qBittorrent.ini")
    }

    static var isRunning: Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier).isEmpty
    }

    struct Values: Equatable {
        var port: Int?
        var interface: String?
    }

    /// Current values in the file, or nil if it can't be read.
    static func read() -> Values? {
        guard let text = try? String(contentsOf: fileURL, encoding: .utf8) else { return nil }
        var values = Values()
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
            if key == #"Session\Port"# { values.port = Int(value) }
            if key == #"Session\Interface"# { values.interface = value }
        }
        return values
    }

    /// Writes the port (and interface, if given) into the [BitTorrent] section.
    /// Returns false when qBittorrent is running or the file can't be written.
    @discardableResult
    static func write(port: Int, interface: String?) -> Bool {
        guard !isRunning, let text = try? String(contentsOf: fileURL, encoding: .utf8) else { return false }

        var updates: [(key: String, value: String)] = [(#"Session\Port"#, String(port))]
        if let interface {
            updates.append((#"Session\Interface"#, interface))
            updates.append((#"Session\InterfaceName"#, interface))
        }

        var lines = text.components(separatedBy: "\n")
        var sectionStart: Int?
        var sectionEnd = lines.count
        for (i, line) in lines.enumerated() {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("[") else { continue }
            if trimmed == "[BitTorrent]" {
                sectionStart = i
            } else if sectionStart != nil {
                sectionEnd = i
                break
            }
        }
        if sectionStart == nil {
            if lines.last?.isEmpty == false { lines.append("") }
            lines.append("[BitTorrent]")
            sectionStart = lines.count - 1
            sectionEnd = lines.count
        }

        var insertAt = sectionEnd
        // Keep new keys before the blank line that usually ends a section.
        while insertAt - 1 > sectionStart!, lines[insertAt - 1].trimmingCharacters(in: .whitespaces).isEmpty {
            insertAt -= 1
        }
        for update in updates {
            let prefix = update.key + "="
            if let index = lines[(sectionStart! + 1)..<sectionEnd].firstIndex(where: { $0.hasPrefix(prefix) }) {
                lines[index] = prefix + update.value
            } else {
                lines.insert(prefix + update.value, at: insertAt)
                insertAt += 1
                sectionEnd += 1
            }
        }

        do {
            try lines.joined(separator: "\n").write(to: fileURL, atomically: true, encoding: .utf8)
            return true
        } catch {
            return false
        }
    }
}
