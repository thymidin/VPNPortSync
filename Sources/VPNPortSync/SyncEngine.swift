import Foundation
import AppKit
import Network
import UserNotifications

/// Periodically reads the VPN's forwarded port and pushes it to qBittorrent.
@MainActor
final class SyncEngine: ObservableObject {
    enum Status: Equatable {
        case starting
        case ok
        case paused
        case prepared(String)
        case vpnDown
        case warning(String)
        case error(String)

        var summary: String {
            switch self {
            case .starting: return String(localized: "Starting…")
            case .ok: return String(localized: "Port synchronized")
            case .paused: return String(localized: "Paused")
            case .prepared(let name): return String(localized: "\(name) closed — port ready for its next launch")
            case .vpnDown: return String(localized: "VPN not connected")
            case .warning(let m), .error(let m): return m
            }
        }
    }

    @Published private(set) var status: Status = .starting
    @Published private(set) var vpnPort: Int?
    @Published private(set) var clientPort: Int?
    @Published private(set) var interface: String?
    @Published private(set) var lastSync: Date?
    @Published private(set) var isPaused = false

    private var timer: Timer?
    private var client: TorrentClient?
    private var clientSignature = ""
    private var syncing = false
    private var lastLogged = ""
    private var natpmpFailures = 0
    private var lastRestart = Date.distantPast
    private let pathMonitor = NWPathMonitor()
    private var pendingNetworkSync: DispatchWorkItem?

    static let logURL: URL = {
        let dir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("VPNPortSync.log")
    }()

    init() {
        AppSettings.registerDefaults()
        Task { @MainActor [weak self] in self?.start() }
    }

    var symbolName: String {
        switch status {
        case .ok, .prepared: return "checkmark.shield.fill"
        case .starting, .paused: return "shield"
        case .vpnDown, .warning: return "exclamationmark.shield.fill"
        case .error: return "xmark.shield.fill"
        }
    }

    // MARK: - Control

    func start() {
        if AppSettings.load().notify {
            UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
        }
        reschedule()
        watchNetwork()
        watchClientLaunch()
        Task { await syncNow() }
    }

    /// Syncs about 3 s after any network change (VPN reconnect, wake from
    /// sleep, new Wi-Fi) instead of waiting for the next cycle.
    private func watchNetwork() {
        pathMonitor.pathUpdateHandler = { [weak self] _ in
            Task { @MainActor [weak self] in self?.networkChanged() }
        }
        pathMonitor.start(queue: DispatchQueue(label: "vpnportsync.path"))
    }

    /// Syncs a few seconds after qBittorrent or Transmission starts, once its
    /// Web UI / RPC is up, instead of waiting for the next cycle.
    private func watchClientLaunch() {
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            let id = app?.bundleIdentifier ?? ""
            guard ClientKind.allCases.contains(where: { $0.bundleIdentifier == id }) else { return }
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 4_000_000_000)
                await self?.syncNow()
            }
        }
    }

    private func networkChanged() {
        pendingNetworkSync?.cancel()
        let item = DispatchWorkItem { [weak self] in
            Task { @MainActor [weak self] in await self?.syncNow() }
        }
        pendingNetworkSync = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: item)
    }

    /// Call after the settings change.
    func reload() {
        client = nil
        clientSignature = ""
        reschedule()
        Task { await syncNow() }
    }

    func togglePause() {
        isPaused.toggle()
        if isPaused {
            status = .paused
            log("Paused")
        } else {
            log("Resumed")
            Task { await syncNow() }
        }
    }

    private func reschedule() {
        timer?.invalidate()
        let interval = AppSettings.load().effectiveInterval
        timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.syncNow() }
        }
    }

    // MARK: - Sync

    func syncNow() async {
        guard !isPaused, !syncing else { return }
        syncing = true
        defer { syncing = false }

        let settings = AppSettings.load()

        // 1. Is the VPN up? Look at the interface used to reach the gateway
        //    (NAT-PMP) or the internet (fixed port).
        let probe = settings.natpmpGateway ?? "1.1.1.1"
        let iface = await Task.detached { NetworkInfo.interface(toward: probe) }.value
        guard let iface, NetworkInfo.isTunnel(iface) else {
            interface = nil
            vpnPort = nil
            setStatus(.vpnDown, log: "VPN not connected (interface: \(iface ?? "none"))")
            return
        }
        interface = iface

        // 2. Forwarded port.
        let port: Int
        if let gateway = settings.natpmpGateway {
            do {
                _ = try? await NATPMP.map(gateway: gateway, proto: .udp)
                port = try await NATPMP.map(gateway: gateway, proto: .tcp).publicPort
                natpmpFailures = 0
            } catch {
                natpmpFailures += 1
                // A lost renewal is harmless: the mapping lasts 60 s and the
                // next cycle renews it. Only report repeated failures.
                if natpmpFailures < 3, vpnPort != nil {
                    log("NAT-PMP renewal failed (\(natpmpFailures)/3), retrying next cycle")
                    return
                }
                vpnPort = nil
                let hint = String(localized: "Check that port forwarding is on and that you are connected to a P2P server.")
                setStatus(.error(error.localizedDescription + " — " + hint),
                          log: "\(error.localizedDescription) — \(hint)")
                return
            }
        } else {
            guard (1...65535).contains(settings.staticPort) else {
                setStatus(.warning(String(localized: "No fixed port configured")), log: "No fixed port configured in Settings")
                return
            }
            port = settings.staticPort
        }
        let previousPort = vpnPort
        vpnPort = port

        // 3. Torrent client.
        var wantedInterface: String?
        if settings.client.canBindInterface {
            switch settings.interfaceMode {
            case .auto: wantedInterface = iface
            case .manual: wantedInterface = settings.interfaceName.isEmpty ? nil : settings.interfaceName
            case .off: wantedInterface = nil
            }
        }

        switch settings.controlMode {
        case .settingsFile:
            await syncViaSettings(settings, port: port, interface: wantedInterface, vpnInterface: iface)
        case .webUI:
            await syncViaWebUI(settings, port: port, interface: wantedInterface,
                               vpnInterface: iface, previousPort: previousPort)
        }
    }

    // MARK: - Settings-file mode (no Web UI)

    private func syncViaSettings(_ settings: AppSettings, port: Int, interface: String?, vpnInterface: String) async {
        let local = settings.client.localConfig
        let name = local.name
        guard let current = local.read() else {
            clientPort = nil
            setStatus(.warning(String(localized: "\(name) settings not found: open \(name) once")),
                      log: "\(name) settings not found")
            return
        }
        let upToDate = current.listenPort == port && (interface == nil || current.networkInterface == interface)
        let running = local.isRunning

        if upToDate {
            clientPort = port
            lastSync = Date()
            if running {
                setStatus(.ok, log: "OK: port \(port) on \(vpnInterface)")
            } else {
                setStatus(.prepared(name), log: "\(name) closed, settings already on port \(port)")
            }
            return
        }

        if !running {
            if local.write(port: port, interface: interface) {
                clientPort = port
                lastSync = Date()
                setStatus(.prepared(name), log: "\(name) closed: port \(port)"
                          + (interface.map { " and interface \($0)" } ?? "") + " written to its settings")
            } else {
                setStatus(.warning(String(localized: "Could not write \(name)'s settings")),
                          log: "Could not write \(name)'s settings")
            }
            return
        }

        // Running with an old port: restart it to apply the new one.
        clientPort = current.listenPort
        guard settings.restartClient else {
            setStatus(.warning(String(localized: "Restart \(name) to use port \(port)")),
                      log: "\(name) uses port \(current.listenPort.map { String($0) } ?? "?"), restart needed for \(port)")
            return
        }
        guard Date().timeIntervalSince(lastRestart) > 120 else { return }
        lastRestart = Date()
        await restart(local, port: port, interface: interface, notify: settings.notify)
    }

    /// Quits the client cleanly, writes its settings, then reopens it in the background.
    private func restart(_ local: LocalClientConfig, port: Int, interface: String?, notify shouldNotify: Bool) async {
        let name = local.name
        guard let app = local.runningApplication else { return }
        let appURL = app.bundleURL
        log("Restarting \(name) to apply port \(port)")
        app.terminate()
        var waited = 0.0
        while !app.isTerminated, waited < 30 {
            try? await Task.sleep(nanoseconds: 500_000_000)
            waited += 0.5
        }
        guard app.isTerminated else {
            setStatus(.warning(String(localized: "\(name) did not quit: close it to apply port \(port)")),
                      log: "\(name) did not quit within 30 s (a dialog may be open)")
            return
        }
        try? await Task.sleep(nanoseconds: 1_000_000_000)  // let it finish saving
        guard local.write(port: port, interface: interface) else {
            setStatus(.warning(String(localized: "Could not write \(name)'s settings")),
                      log: "Could not write \(name)'s settings after quitting it")
            return
        }
        if let appURL {
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = false
            _ = try? await NSWorkspace.shared.openApplication(at: appURL, configuration: configuration)
        }
        clientPort = port
        lastSync = Date()
        setStatus(.ok, log: "\(name) restarted on port \(port)")
        if shouldNotify {
            notify(String(localized: "\(name) restarted"), String(localized: "\(name) now listens on port \(port)."))
        }
    }

    // MARK: - Web UI mode

    private func syncViaWebUI(_ settings: AppSettings, port: Int, interface: String?,
                              vpnInterface: String, previousPort: Int?) async {
        guard let tc = makeClient(settings) else {
            setStatus(.error(String(localized: "Invalid torrent client address")), log: "Invalid torrent client address: \(settings.clientURL)")
            return
        }
        do {
            let prefs = try await tc.currentSettings()
            let portDiffers = prefs.listenPort != port
            let ifaceDiffers = interface != nil && prefs.networkInterface != interface
            if portDiffers || ifaceDiffers {
                try await tc.apply(port: port, networkInterface: interface)
                log("\(tc.name) updated: port \(prefs.listenPort.map { String($0) } ?? "?") → \(port)"
                    + (interface.map { ", interface \(prefs.networkInterface ?? "?") → \($0)" } ?? ""))
                if settings.notify, let previousPort, previousPort != port {
                    notify(String(localized: "Forwarded port changed"), String(localized: "\(tc.name) now listens on port \(port)."))
                }
            }
            clientPort = port
            lastSync = Date()
            setStatus(.ok, log: "OK: port \(port) on \(vpnInterface)")
        } catch {
            clientPort = nil
            // Client closed: prepare its settings so it starts with the right values.
            let local = settings.client.localConfig
            if !local.isRunning, let current = local.read() {
                let upToDate = current.listenPort == port && (interface == nil || current.networkInterface == interface)
                if upToDate || local.write(port: port, interface: interface) {
                    lastSync = Date()
                    setStatus(.prepared(local.name), log: "\(local.name) closed: settings ready on port \(port)")
                    return
                }
            }
            setStatus(.warning(error.localizedDescription), log: error.localizedDescription)
        }
    }

    private func makeClient(_ settings: AppSettings) -> TorrentClient? {
        let signature = settings.client.rawValue + "|" + settings.clientURL + "|" + settings.clientUser
        if let client, signature == clientSignature { return client }
        guard let url = URL(string: settings.clientURL.trimmingCharacters(in: .whitespaces)),
              url.scheme != nil, url.host != nil else { return nil }
        let password = Keychain.readPassword(for: settings.client)
        let new: TorrentClient
        switch settings.client {
        case .qbittorrent:
            new = QBittorrentClient(baseURL: url, username: settings.clientUser, password: password)
        case .transmission, .retransmission:
            new = TransmissionClient(baseURL: url, username: settings.clientUser, password: password)
        }
        client = new
        clientSignature = signature
        return new
    }

    // MARK: - Status, log, notifications

    private func setStatus(_ new: Status, log message: String) {
        let wasDown = status == .vpnDown
        status = new
        log(message)
        if new == .vpnDown, !wasDown, AppSettings.load().notify, lastSync != nil {
            notify(String(localized: "VPN disconnected"), String(localized: "Port synchronization is waiting for the VPN."))
        }
    }

    /// Appends to ~/Library/Logs/VPNPortSync.log, skipping repeated lines.
    private func log(_ message: String) {
        guard message != lastLogged else { return }
        lastLogged = message
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let line = "\(formatter.string(from: Date())) \(message)\n"
        let url = Self.logURL
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile()
            handle.write(Data(line.utf8))
            try? handle.close()
        } else {
            try? Data(line.utf8).write(to: url)
        }
    }

    private func notify(_ title: String, _ body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }
}
