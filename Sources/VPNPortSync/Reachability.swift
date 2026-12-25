import Foundation
import AppKit

/// Asks ifconfig.co (free, open source: github.com/mpolden/echoip) to connect
/// to a port of the address it sees, which is the VPN's.
enum PortTest {
    enum Answer: Equatable {
        case reachable
        case unreachable(String)   // the service's reason: "refused", "timeout"…
        case noAnswer
    }

    /// curl rather than URLSession, to force IPv4: forwarded ports are IPv4 only.
    static func run(port: Int) -> Answer {
        guard let result = Shell.run("/usr/bin/curl",
                                     ["-4", "-s", "-m", "20", "https://ifconfig.co/port/\(port)"]),
              result.status == 0 else { return .noAnswer }
        return parse(result.output, port: port)
    }

    static func parse(_ output: String, port: Int) -> Answer {
        struct Reply: Decodable {
            let port: Int
            let reachable: Bool
            let status: String?
        }
        guard let reply = try? JSONDecoder().decode(Reply.self, from: Data(output.utf8)),
              reply.port == port else { return .noAnswer }
        return reply.reachable ? .reachable : .unreachable(reply.status ?? "unknown")
    }
}

extension SyncEngine {
    /// Started by the user only. Shows the result in a dialog and in the menu.
    func testFromInternet() async {
        guard !isTestingPort, !isPaused, let port = vpnPort else { return }
        isTestingPort = true
        defer { isTestingPort = false }
        let settings = AppSettings.load()
        let name = settings.client.label
        let title = String(localized: "Port test")

        // Nothing answers on the port while the client is closed.
        if !settings.usesRemoteClient, !settings.client.localConfig.isRunning {
            showResult(title, String(localized: "Open \(name) first: the port only answers while it is running."))
            return
        }
        if let clientPort, clientPort != port {
            showResult(title, String(localized: "\(name) still uses port \(clientPort): restart it, then test again."))
            return
        }
        // Never go out through the normal connection: it would test, and show, the home address.
        let route = await Task.detached { NetworkInfo.interface(toward: "1.1.1.1") }.value
        guard let route, NetworkInfo.isTunnel(route) else {
            showResult(title, String(localized: "Your internet traffic doesn’t go through the VPN, so the port can’t be tested."))
            return
        }

        var answer = await Task.detached { PortTest.run(port: port) }.value
        if answer != .reachable {
            // One miss can be bad luck: try once more.
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            answer = await Task.detached { PortTest.run(port: port) }.value
        }
        guard vpnPort == port else {
            showResult(title, String(localized: "The VPN’s port changed during the test: try again."))
            return
        }

        switch answer {
        case .reachable:
            internetTest = InternetTest(port: port, reachable: true, date: Date())
            Log.append("Internet test: port \(port) reachable")
            showResult(String(localized: "Port \(port) is reachable from the internet"),
                       String(localized: "Other people can connect to \(name)."))
        case .unreachable(let reason):
            internetTest = InternetTest(port: port, reachable: false, date: Date())
            Log.append("Internet test: port \(port) not reachable (\(reason))")
            showResult(String(localized: "Port \(port) is not reachable from the internet"),
                       String(localized: "If \(name) has just started, wait a minute and test again. Otherwise reconnect the VPN, and check that port forwarding is on."))
        case .noAnswer:
            Log.append("Internet test: no answer from ifconfig.co")
            showResult(title, String(localized: "The test service (ifconfig.co) didn’t answer. This says nothing about your port: try again later."))
        }
    }

    /// Run from the run loop, not from a task: a modal dialog opened inside a
    /// task would hold back the next syncs, and the VPN's port would expire.
    private func showResult(_ title: String, _ text: String) {
        RunLoop.main.perform {
            MainActor.assumeIsolated {
                NSApp.activate(ignoringOtherApps: true)
                let alert = NSAlert()
                alert.messageText = title
                alert.informativeText = text
                alert.runModal()
            }
        }
    }
}
