import Foundation
import AppKit

enum WriteResult {
    case unchanged, written, failed
}

/// A client's settings, read and written by the app while the client is closed.
protocol LocalClientConfig {
    var kind: ClientKind { get }
    /// Current values, or nil if the settings can't be found.
    func read() -> ClientSettings?
    /// Writes the port (and interface when supported), only while the client is closed.
    /// `silenceQuitPrompt` turns off a "really quit?" dialog that would block a restart.
    func write(port: Int, interface: String?, silenceQuitPrompt: Bool) -> WriteResult
    /// Lets the running client quit without asking. Returns what to undo once it has quit.
    func suspendQuitPrompt() -> (() -> Void)?
}

extension LocalClientConfig {
    var name: String { kind.label }

    var runningApplication: NSRunningApplication? {
        NSRunningApplication.runningApplications(withBundleIdentifier: kind.bundleIdentifier)
            .first { !$0.isTerminated }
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
        return Self.parse(text)
    }

    func write(port: Int, interface: String?, silenceQuitPrompt: Bool) -> WriteResult {
        guard !isRunning, let text = try? String(contentsOf: Self.fileURL, encoding: .utf8) else { return .failed }
        let updated = Self.updated(text, port: port, interface: interface, silenceQuitPrompt: silenceQuitPrompt)
        guard updated != text else { return .unchanged }
        do {
            try updated.write(to: Self.fileURL, atomically: true, encoding: .utf8)
            return .written
        } catch {
            return .failed
        }
    }

    /// qBittorrent keeps its settings in memory while it runs: nothing to do from outside.
    func suspendQuitPrompt() -> (() -> Void)? { nil }

    // MARK: File format

    static func parse(_ text: String) -> ClientSettings {
        var values = ClientSettings()
        var inSection = false
        for line in text.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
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

    /// The file's text with the new values, everything else left as it was.
    static func updated(_ text: String, port: Int, interface: String?, silenceQuitPrompt: Bool) -> String {
        var lines = text.components(separatedBy: "\n")
        upsert(&lines, section: "BitTorrent", key: #"Session\Port"#, value: String(port))
        if let interface {
            upsert(&lines, section: "BitTorrent", key: #"Session\Interface"#, value: interface)
            upsert(&lines, section: "BitTorrent", key: #"Session\InterfaceName"#, value: interface)
        }
        // UPnP / NAT-PMP toward the home router is useless behind a VPN.
        upsert(&lines, section: "Network", key: "PortForwardingEnabled", value: "false")
        if silenceQuitPrompt {
            upsert(&lines, section: "Preferences", key: #"General\ExitConfirm"#, value: "false")
        }
        return lines.joined(separator: "\n")
    }

    /// Sets `key=value` in `[section]`, adding the section or the key if needed.
    private static func upsert(_ lines: inout [String], section: String, key: String, value: String) {
        let header = "[\(section)]"
        var start: Int?
        var end = lines.count
        for (i, line) in lines.enumerated() {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.hasPrefix("[") else { continue }
            if trimmed == header {
                start = i
            } else if start != nil {
                end = i
                break
            }
        }
        guard let start else {
            while let last = lines.last, last.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                lines.removeLast()
            }
            if !lines.isEmpty { lines.append("") }
            lines += [header, "\(key)=\(value)", ""]
            return
        }
        let prefix = key + "="
        if let index = lines[(start + 1)..<end].firstIndex(where: { $0.hasPrefix(prefix) }) {
            lines[index] = prefix + value
            return
        }
        var insertAt = end
        while insertAt - 1 > start, lines[insertAt - 1].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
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

    private func value(_ key: String) -> CFPropertyList? {
        CFPreferencesCopyAppValue(key as CFString, domain)
    }

    func read() -> ClientSettings? {
        CFPreferencesAppSynchronize(domain)
        return ClientSettings(listenPort: (value("BindPort") as? NSNumber)?.intValue, networkInterface: nil)
    }

    func write(port: Int, interface: String?, silenceQuitPrompt: Bool) -> WriteResult {
        guard !isRunning else { return .failed }
        CFPreferencesAppSynchronize(domain)
        let wanted: [(String, NSNumber)] = [
            ("BindPort", NSNumber(value: port)),
            ("RandomPort", NSNumber(value: false)),
            ("NatTraversal", NSNumber(value: false))
        ]
        let changes = wanted.filter { (value($0.0) as? NSNumber) != $0.1 }
        guard !changes.isEmpty else { return .unchanged }
        for (key, new) in changes {
            CFPreferencesSetAppValue(key as CFString, new, domain)
        }
        return CFPreferencesAppSynchronize(domain) ? .written : .failed
    }

    /// Transmission asks before quitting while transfers are active (key
    /// CheckQuit, read when quitting): turned off just for the restart.
    func suspendQuitPrompt() -> (() -> Void)? {
        let domain = self.domain
        let key = "CheckQuit" as CFString
        let previous = CFPreferencesCopyAppValue(key, domain)
        if let previous = previous as? NSNumber, !previous.boolValue { return nil }
        CFPreferencesSetAppValue(key, kCFBooleanFalse, domain)
        CFPreferencesAppSynchronize(domain)
        return {
            CFPreferencesSetAppValue(key, previous, domain)
            CFPreferencesAppSynchronize(domain)
        }
    }
}
