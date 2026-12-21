import Foundation

/// Reads the forwarded port from the Private Internet Access app through its
/// own command-line tool, so no account details are needed here.
enum PIA {
    enum PortState: Equatable {
        case port(Int)
        case inactive      // port forwarding off, or VPN disconnected
        case attempting    // connected, port being requested
        case failed
        case unavailable   // this region has no port forwarding
        case unknown
    }

    static let toolPaths = [
        "/usr/local/bin/piactl",
        "/Applications/Private Internet Access.app/Contents/MacOS/piactl"
    ]

    static var toolPath: String? {
        toolPaths.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    static func forwardedPort() -> PortState {
        guard let tool = toolPath,
              let result = Shell.run(tool, ["get", "portforward"]), result.status == 0 else { return .unknown }
        return parse(result.output)
    }

    static func parse(_ output: String) -> PortState {
        let text = output.trimmingCharacters(in: .whitespacesAndNewlines)
        if let port = Int(text), (1...65535).contains(port) { return .port(port) }
        switch text {
        case "Inactive": return .inactive
        case "Attempting": return .attempting
        case "Failed": return .failed
        case "Unavailable": return .unavailable
        default: return .unknown
        }
    }
}
