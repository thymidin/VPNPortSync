import Foundation

enum NetworkInfo {
    /// Name of the interface macOS uses to reach `host` (e.g. "utun4"),
    /// read from `route -n get`.
    static func interface(toward host: String) -> String? {
        guard let text = Shell.run("/sbin/route", ["-n", "get", host])?.output else { return nil }
        for line in text.split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("interface:") {
                return trimmed.dropFirst("interface:".count).trimmingCharacters(in: .whitespaces)
            }
        }
        return nil
    }

    /// True for interfaces created by VPN clients.
    static func isTunnel(_ name: String) -> Bool {
        ["utun", "ipsec", "ppp", "tun", "tap", "wg"].contains { name.hasPrefix($0) }
    }

    /// Whether process `pid` really holds `port` open on this Mac, or nil if
    /// that can't be told. Local check only: nothing is sent on the network.
    static func isListening(pid: Int32, port: Int) -> Bool? {
        guard let result = Shell.run("/usr/sbin/lsof",
                                     ["-nP", "-a", "-p", String(pid), "-i", ":\(port)", "-Fn"]) else { return nil }
        return hasListener(lsofOutput: result.output, port: port)
    }

    /// Looks for a socket bound to `port` in `lsof -Fn` output, ignoring
    /// established connections ("local->remote").
    static func hasListener(lsofOutput: String, port: Int) -> Bool {
        lsofOutput.split(separator: "\n").contains { line in
            line.hasPrefix("n") && !line.contains("->") && line.hasSuffix(":\(port)")
        }
    }
}
