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
        case prepared
        case vpnDown
        case warning(String)
        case error(String)

        var summary: String {
            switch self {
            case .starting: return String(localized: "Starting…")
            case .ok: return String(localized: "Port synchronized")
            case .paused: return String(localized: "Paused")
            case .prepared: return String(localized: "qBittorrent closed — port ready for its next launch")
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
            guard id == QBittorrentConfig.bundleIdentifier || id == "org.m0k.transmission" else { return }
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
        let wantedInterface: String?
        switch settings.interfaceMode {
        case .auto: wantedInterface = iface
        case .manual: wantedInterface = settings.interfaceName.isEmpty ? nil : settings.interfaceName
        case .off: wantedInterface = nil
        }

        guard let tc = makeClient(settings) else {
            setStatus(.error(String(localized: "Invalid torrent client address")), log: "Invalid torrent client address: \(settings.clientURL)")
            return
        }
        let bindInterface = tc.canBindInterface ? wantedInterface : nil
        do {
            let prefs = try await tc.currentSettings()
            let portDiffers = prefs.listenPort != port
            let ifaceDiffers = bindInterface != nil && prefs.networkInterface != bindInterface
            if portDiffers || ifaceDiffers {
                try await tc.apply(port: port, networkInterface: bindInterface)
                log("\(tc.name) updated: port \(prefs.listenPort.map { String($0) } ?? "?") → \(port)"
                    + (bindInterface.map { ", interface \(prefs.networkInterface ?? "?") → \($0)" } ?? ""))
                if settings.notify, let previousPort, previousPort != port {
                    notify(String(localized: "Forwarded port changed"), String(localized: "\(tc.name) now listens on port \(port)."))
                }
            }
            clientPort = port
            lastSync = Date()
            setStatus(.ok, log: "OK: port \(port) on \(iface)")
        } catch {
            clientPort = nil
            // qBittorrent closed: write the port into its settings file so it
            // starts with the right values.
            if prepareClosedQBittorrent(settings, port: port, interface: wantedInterface) {
                lastSync = Date()
                setStatus(.prepared, log: "qBittorrent closed: port \(port)"
                          + (wantedInterface.map { " and interface \($0)" } ?? "") + " written to its settings file")
            } else {
                setStatus(.warning(error.localizedDescription), log: error.localizedDescription)
            }
        }
    }

    /// True when qBittorrent (on this Mac) is closed and its settings file
    /// now holds the right port and interface.
    private func prepareClosedQBittorrent(_ settings: AppSettings, port: Int, interface: String?) -> Bool {
        guard settings.client == .qbittorrent,
              let host = URL(string: settings.qbURL)?.host,
              ["127.0.0.1", "localhost", "::1"].contains(host),
              !QBittorrentConfig.isRunning,
              let current = QBittorrentConfig.read() else { return false }
        if current.port == port, interface == nil || current.interface == interface { return true }
        return QBittorrentConfig.write(port: port, interface: interface)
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
        case .transmission:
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
