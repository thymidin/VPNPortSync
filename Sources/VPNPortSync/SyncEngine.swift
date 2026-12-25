import Foundation
import AppKit
import Network

/// Periodically reads the VPN's forwarded port and passes it to the torrent client.
@MainActor
final class SyncEngine: ObservableObject {
    static let shared = SyncEngine()

    enum Status: Equatable {
        case starting
        case setupNeeded
        case ok
        case paused
        case prepared(String)
        case restarting(String)
        case vpnDown
        case warning(String)
        case error(String)

        var summary: String {
            switch self {
            case .starting: return String(localized: "Starting…")
            case .setupNeeded: return String(localized: "Setup not finished")
            case .ok: return String(localized: "Port synchronized")
            case .paused: return String(localized: "Paused")
            case .prepared(let name): return String(localized: "\(name) closed — port ready for its next launch")
            case .restarting(let name): return String(localized: "Restarting \(name)…")
            case .vpnDown: return String(localized: "VPN not connected")
            case .warning(let m), .error(let m): return m
            }
        }
    }

    /// What the torrent client should be using.
    struct Target: Equatable {
        var port: Int
        var interface: String?
    }

    @Published private(set) var status: Status = .starting
    @Published private(set) var vpnPort: Int?
    @Published private(set) var clientPort: Int?
    @Published private(set) var interface: String?
    @Published private(set) var lastSync: Date?
    @Published private(set) var isPaused = false
    /// Whether the client really holds the port open on this Mac; nil when unknown.
    @Published private(set) var isListening: Bool?
    /// Set while the open client uses an old port and waits for a restart.
    @Published private(set) var pendingRestart: Target?
    /// True from the moment the client is asked to quit until it is reopened.
    /// The app must not quit meanwhile, or the client would stay closed.
    @Published private(set) var isRestartingClient = false

    /// Last test from the internet, started by the user.
    struct InternetTest: Equatable {
        let port: Int
        let reachable: Bool
        let date: Date
    }
    @Published var internetTest: InternetTest?
    @Published var isTestingPort = false

    private var started = false
    private var timer: Timer?
    private var client: TorrentClient?
    private var clientSignature = ""
    private var syncing = false
    private var syncAgain = false
    private var lastLogged = ""
    private var natpmpFailures = 0
    private var listenFailures = 0
    private let pathMonitor = NWPathMonitor()
    private var pendingNetworkSync: DispatchWorkItem?

    // Client restarts
    private var target: Target?
    private var lastRestart = Date.distantPast
    private var lastRestartTarget: Target?
    private var failedTarget: Target?
    private var announcedTarget: Target?
    private var askAgainAt = Date.distantFuture

    private init() {
        AppSettings.registerDefaults()
        Task { @MainActor [weak self] in self?.launch() }
    }

    var symbolName: String {
        switch status {
        case .ok, .prepared: return "checkmark.shield.fill"
        case .starting, .paused, .setupNeeded, .restarting: return "shield"
        case .vpnDown, .warning: return "exclamationmark.shield.fill"
        case .error: return "xmark.shield.fill"
        }
    }

    // MARK: - Control

    private func launch() {
        Notifier.shared.onRestartAnswer = { [weak self] now in
            if now {
                self?.restartClientNow()
            } else {
                self?.askAgainAt = Date().addingTimeInterval(3600)
            }
        }
        if Setup.isDone {
            start()
        } else {
            // First launch: touch nothing before the user has chosen a client.
            status = .setupNeeded
            Task {
                try? await Task.sleep(nanoseconds: 500_000_000)  // app fully launched
                SetupWindow.show()
            }
        }
    }

    private func start() {
        started = true
        if AppSettings.load().notify { Notifier.shared.requestAuthorization() }
        reschedule()
        watchNetwork()
        watchWorkspace()
        Task { await syncNow() }
    }

    /// Syncs about 3 s after any network change (VPN reconnect, new Wi-Fi)
    /// instead of waiting for the next cycle.
    private func watchNetwork() {
        pathMonitor.pathUpdateHandler = { [weak self] _ in
            Task { @MainActor [weak self] in self?.networkChanged() }
        }
        pathMonitor.start(queue: DispatchQueue(label: "vpnportsync.path"))
    }

    /// Syncs a few seconds after the client starts or the Mac wakes up.
    private func watchWorkspace() {
        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(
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
        center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in self?.networkChanged() }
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

    /// Call after the settings change (or the first setup).
    func reload() {
        client = nil
        clientSignature = ""
        natpmpFailures = 0
        clearRestartState()
        clientPort = nil
        isListening = nil
        guard started else {
            status = .starting
            start()
            return
        }
        if AppSettings.load().notify { Notifier.shared.requestAuthorization() }
        reschedule()
        Task { await syncNow() }
    }

    func togglePause() {
        isPaused.toggle()
        if isPaused {
            status = .paused
            log("Paused")
        } else {
            status = .starting
            log("Resumed")
            Task { await syncNow() }
        }
    }

    /// Returns once no client restart is in progress.
    func waitForClientRestart() async {
        while isRestartingClient {
            try? await Task.sleep(nanoseconds: 300_000_000)
        }
    }

    private func reschedule() {
        timer?.invalidate()
        let interval = AppSettings.load().effectiveInterval
        timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in await self?.syncNow() }
        }
    }

    // MARK: - Sync

    func syncNow() async {
        guard started, !isPaused else { return }
        guard !syncing else {
            // Settings changed, client opened…: run once more afterwards.
            syncAgain = true
            return
        }
        syncing = true
        repeat {
            syncAgain = false
            await sync()
        } while syncAgain && !isPaused
        syncing = false
    }

    private func sync() async {
        let settings = AppSettings.load()

        // 1. Is the VPN up? Look at the interface used to reach the gateway
        //    (NAT-PMP) or the internet (other providers).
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
        let previousPort = vpnPort
        guard let port = await forwardedPort(settings) else { return }
        vpnPort = port

        // 3. Torrent client. Skip it if something changed while waiting.
        guard !isPaused, !syncAgain else { return }
        let wanted = Target(port: port, interface: settings.wantedInterface(vpn: iface))
        target = wanted
        guard !isRestartingClient else { return }

        switch settings.controlMode {
        case .settingsFile:
            await syncViaSettings(settings, target: wanted, vpnInterface: iface)
        case .webUI:
            await syncViaWebUI(settings, target: wanted, vpnInterface: iface, previousPort: previousPort)
        }
    }

    /// The VPN's port, or nil after reporting why there is none.
    private func forwardedPort(_ settings: AppSettings) async -> Int? {
        switch settings.provider {
        case .proton, .natpmp:
            let gateway = settings.natpmpGateway ?? ""
            do {
                _ = try? await NATPMP.map(gateway: gateway, proto: .udp)
                let port = try await NATPMP.map(gateway: gateway, proto: .tcp).publicPort
                natpmpFailures = 0
                return port
            } catch {
                natpmpFailures += 1
                // A lost renewal is harmless: the mapping lasts 60 s and the
                // next cycle renews it. Only report repeated failures.
                if natpmpFailures < 3, vpnPort != nil {
                    log("NAT-PMP renewal failed (\(natpmpFailures)/3), retrying next cycle")
                    return nil
                }
                vpnPort = nil
                let hint = String(localized: "Check that port forwarding is on and that you are connected to a P2P server.")
                setStatus(.error(error.localizedDescription + " — " + hint),
                          log: "\(error.localizedDescription) — \(hint)")
                return nil
            }

        case .pia:
            guard PIA.toolPath != nil else {
                vpnPort = nil
                setStatus(.error(String(localized: "The Private Internet Access app is not installed")),
                          log: "piactl not found")
                return nil
            }
            let state = await Task.detached { PIA.forwardedPort() }.value
            if case .port(let port) = state { return port }
            vpnPort = nil
            let message: String
            switch state {
            case .inactive:
                message = String(localized: "Turn on port forwarding in Private Internet Access, then reconnect")
            case .attempting:
                message = String(localized: "Private Internet Access is requesting a port…")
            case .unavailable:
                message = String(localized: "This Private Internet Access region has no port forwarding: choose another one")
            case .failed:
                message = String(localized: "Private Internet Access could not get a port: reconnect the VPN")
            default:
                message = String(localized: "No answer from the Private Internet Access app")
            }
            setStatus(.warning(message), log: "PIA port forwarding: \(state)")
            return nil

        case .staticPort:
            guard (1...65535).contains(settings.staticPort) else {
                vpnPort = nil
                setStatus(.warning(String(localized: "No fixed port configured")), log: "No fixed port configured in Settings")
                return nil
            }
            return settings.staticPort
        }
    }

    // MARK: - Settings-file mode (no Web UI)

    private func syncViaSettings(_ settings: AppSettings, target: Target, vpnInterface: String) async {
        let local = settings.client.localConfig
        let name = local.name
        guard let current = local.read() else {
            clientPort = nil
            setStatus(.warning(String(localized: "\(name) settings not found: open \(name) once")),
                      log: "\(name) settings not found")
            return
        }

        guard local.isRunning else {
            clearRestartState()
            isListening = nil
            prepareClosedClient(local, target: target, silenceQuitPrompt: settings.restartPolicy != .never)
            return
        }

        clientPort = current.listenPort
        if Self.matches(current, target) {
            clearRestartState()
            lastSync = Date()
            await reportRunningClient(local, port: target.port, vpnInterface: vpnInterface)
            return
        }

        // Open with an old port: it has to restart to use the new one.
        isListening = nil
        pendingRestart = target
        let oldPort = current.listenPort.map { String($0) } ?? "?"
        let needsRestart = Status.warning(String(localized: "Restart \(name) to use port \(target.port)"))

        switch settings.restartPolicy {
        case .automatic:
            if failedTarget == target {
                return  // already reported; the menu offers to try again
            }
            let elapsed = Date().timeIntervalSince(lastRestart)
            // If the last restart didn't stick, don't restart in a loop.
            guard elapsed > (lastRestartTarget == target ? 3600 : 120) else {
                setStatus(needsRestart, log: "\(name) restarted \(Int(elapsed / 60)) min ago and uses port \(oldPort): not restarting it again yet")
                return
            }
            restartClient(local, settings: settings)

        case .ask:
            setStatus(needsRestart, log: "\(name) uses port \(oldPort), asking before restarting it for \(target.port)")
            if announcedTarget != target || Date() > askAgainAt {
                announcedTarget = target
                askAgainAt = .distantFuture
                Notifier.shared.askRestart(name: name, port: target.port)
            }

        case .never:
            setStatus(needsRestart, log: "\(name) uses port \(oldPort), restart needed for \(target.port)")
            if announcedTarget != target {
                announcedTarget = target
                if settings.notify {
                    Notifier.shared.send(String(localized: "Forwarded port changed"),
                                         String(localized: "Restart \(name) to use port \(target.port)"))
                }
            }
        }
    }

    private static func matches(_ current: ClientSettings, _ target: Target) -> Bool {
        current.listenPort == target.port
            && (target.interface == nil || current.networkInterface == target.interface)
    }

    /// Writes a closed client's settings so that it starts with the right values.
    private func prepareClosedClient(_ local: LocalClientConfig, target: Target, silenceQuitPrompt: Bool) {
        let name = local.name
        switch local.write(port: target.port, interface: target.interface, silenceQuitPrompt: silenceQuitPrompt) {
        case .failed:
            setStatus(.warning(String(localized: "Could not write \(name)'s settings")),
                      log: "Could not write \(name)'s settings")
            return
        case .written:
            log("\(name) closed: port \(target.port)"
                + (target.interface.map { " and interface \($0)" } ?? "") + " written to its settings")
        case .unchanged:
            break
        }
        clientPort = target.port
        lastSync = Date()
        setStatus(.prepared(name), log: "\(name) closed, settings ready on port \(target.port)")
    }

    /// The client has the right settings: check that it really holds the port open.
    private func reportRunningClient(_ local: LocalClientConfig, port: Int, vpnInterface: String) async {
        await checkListening(local, port: port)
        guard !isPaused else { return }
        if isListening == false {
            setStatus(.warning(String(localized: "\(local.name) is set to port \(port) but isn’t listening on it: check its network interface")),
                      log: "\(local.name) is set to port \(port) but no socket is open on it")
        } else {
            setStatus(.ok, log: "OK: port \(port) on \(vpnInterface)")
        }
    }

    /// Two misses in a row are needed, and none in the first minute: a client
    /// with many torrents takes a while to open its port.
    private func checkListening(_ local: LocalClientConfig, port: Int) async {
        guard let app = local.runningApplication,
              Date().timeIntervalSince(app.launchDate ?? .distantPast) > 60 else {
            isListening = nil
            listenFailures = 0
            return
        }
        let pid = app.processIdentifier
        let result = await Task.detached { NetworkInfo.isListening(pid: pid, port: port) }.value
        if result == false {
            listenFailures += 1
            isListening = listenFailures >= 2 ? false : nil
        } else {
            listenFailures = 0
            isListening = result
        }
    }

    // MARK: - Restarting the client

    private func clearRestartState() {
        if pendingRestart != nil { Notifier.shared.withdrawRestartRequest() }
        pendingRestart = nil
        failedTarget = nil
        announcedTarget = nil
        askAgainAt = .distantFuture
    }

    /// From the menu or the notification's button.
    func restartClientNow() {
        let settings = AppSettings.load()
        guard pendingRestart != nil, settings.controlMode == .settingsFile else { return }
        restartClient(settings.client.localConfig, settings: settings)
    }

    /// Runs apart from the sync cycle, which keeps renewing the VPN's port meanwhile.
    private func restartClient(_ local: LocalClientConfig, settings: AppSettings) {
        guard !isRestartingClient, let wanted = target else { return }
        isRestartingClient = true
        lastRestart = Date()
        lastRestartTarget = wanted
        clearRestartState()
        setStatus(.restarting(local.name), log: "Restarting \(local.name) to apply port \(wanted.port)")
        Task {
            await performRestart(local, wanted: wanted, notify: settings.notify,
                                 silenceQuitPrompt: settings.restartPolicy != .never)
            isRestartingClient = false
            await syncNow()
        }
    }

    /// Quits the client cleanly, writes its settings, then always reopens it.
    private func performRestart(_ local: LocalClientConfig, wanted: Target, notify: Bool, silenceQuitPrompt: Bool) async {
        let name = local.name
        guard let app = local.runningApplication else { return }
        let appURL = app.bundleURL
            ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: local.kind.bundleIdentifier)

        let restoreQuitPrompt = local.suspendQuitPrompt()
        if restoreQuitPrompt != nil { try? await Task.sleep(nanoseconds: 500_000_000) }
        app.terminate()

        // Up to 2 minutes: saving many torrents takes time, and a dialog may be open.
        let asked = Date()
        var warned = false
        while !app.isTerminated, Date().timeIntervalSince(asked) < 120 {
            try? await Task.sleep(nanoseconds: 500_000_000)
            if !warned, Date().timeIntervalSince(asked) > 15 {
                warned = true
                setStatus(.warning(String(localized: "\(name) is slow to quit: it may be waiting for your answer")),
                          log: "\(name) has not quit after 15 s (a dialog may be open)")
            }
        }
        restoreQuitPrompt?()
        guard app.isTerminated else {
            failedTarget = wanted
            pendingRestart = wanted
            setStatus(.warning(String(localized: "\(name) did not quit: close it to apply port \(wanted.port)")),
                      log: "\(name) did not quit within 2 min")
            return
        }

        // The port may have changed again while the client was closing.
        var applied = target ?? wanted
        var written = false
        for _ in 0..<3 where !written {
            try? await Task.sleep(nanoseconds: 1_000_000_000)  // let it finish saving
            applied = target ?? wanted
            written = local.write(port: applied.port, interface: applied.interface,
                                  silenceQuitPrompt: silenceQuitPrompt) != .failed
        }
        lastRestartTarget = applied

        // Reopen it whatever happened, unless the user already did.
        var reopened = local.isRunning
        if !reopened, let appURL {
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = false
            reopened = (try? await NSWorkspace.shared.openApplication(at: appURL, configuration: configuration)) != nil
        }

        guard written else {
            failedTarget = applied
            setStatus(.warning(String(localized: "Could not write \(name)'s settings")),
                      log: "Could not write \(name)'s settings after quitting it")
            return
        }
        guard reopened else {
            setStatus(.warning(String(localized: "\(name) could not be reopened: open it yourself")),
                      log: "\(name) could not be reopened")
            Notifier.shared.send(String(localized: "\(name) is closed"),
                                 String(localized: "\(name) could not be reopened: open it yourself"))
            return
        }
        clientPort = applied.port
        lastSync = Date()
        setStatus(.ok, log: "\(name) restarted on port \(applied.port)")
        if notify {
            Notifier.shared.send(String(localized: "\(name) restarted"),
                                 String(localized: "\(name) now uses port \(applied.port)."))
        }
    }

    // MARK: - Web UI mode

    private func syncViaWebUI(_ settings: AppSettings, target: Target, vpnInterface: String, previousPort: Int?) async {
        clearRestartState()
        guard let tc = makeClient(settings) else {
            setStatus(.error(String(localized: "Invalid torrent client address")), log: "Invalid torrent client address: \(settings.clientURL)")
            return
        }
        let local = settings.client.localConfig
        do {
            let prefs = try await tc.currentSettings()
            if !Self.matches(prefs, target) {
                try await tc.apply(port: target.port, networkInterface: target.interface)
                listenFailures = 0
                log("\(tc.name) updated: port \(prefs.listenPort.map { String($0) } ?? "?") → \(target.port)"
                    + (target.interface.map { ", interface \(prefs.networkInterface ?? "?") → \($0)" } ?? ""))
                if settings.notify, let previousPort, previousPort != target.port {
                    Notifier.shared.send(String(localized: "Forwarded port changed"),
                                         String(localized: "\(tc.name) now uses port \(target.port)."))
                }
            }
            clientPort = target.port
            lastSync = Date()
            // The client may run on another machine: only check a local one.
            if !settings.usesRemoteClient {
                await reportRunningClient(local, port: target.port, vpnInterface: vpnInterface)
            } else {
                isListening = nil
                setStatus(.ok, log: "OK: port \(target.port) on \(vpnInterface)")
            }
        } catch {
            clientPort = nil
            isListening = nil
            if !local.isRunning, local.read() != nil {
                prepareClosedClient(local, target: target, silenceQuitPrompt: false)
            } else {
                setStatus(.warning(error.localizedDescription), log: error.localizedDescription)
            }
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
            new = TransmissionClient(name: settings.client.label, baseURL: url,
                                     username: settings.clientUser, password: password)
        }
        client = new
        clientSignature = signature
        return new
    }

    // MARK: - Status, log, diagnostics

    private func setStatus(_ new: Status, log message: String) {
        log(message)
        guard !isPaused else { return }  // paused while a sync was running
        let wasDown = status == .vpnDown
        status = new
        if new == .vpnDown, !wasDown, lastSync != nil, AppSettings.load().notify {
            Notifier.shared.send(String(localized: "VPN disconnected"),
                                 String(localized: "Port synchronization is waiting for the VPN."))
        }
    }

    /// Writes to the log file, skipping repeated lines.
    private func log(_ message: String) {
        guard message != lastLogged else { return }
        lastLogged = message
        Log.append(message)
    }

    /// Text for a bug report: no password, address or IP.
    func diagnostics() -> String {
        let s = AppSettings.load()
        let os = ProcessInfo.processInfo.operatingSystemVersion
        #if arch(arm64)
        let cpu = "Apple Silicon"
        #else
        let cpu = "Intel"
        #endif
        func text(_ port: Int?) -> String { port.map { String($0) } ?? "none" }
        return """
        VPN Port Sync \(Updater.shared.currentVersion)
        macOS \(os.majorVersion).\(os.minorVersion).\(os.patchVersion), \(cpu)
        Provider: \(s.provider.rawValue)
        Client: \(s.client.rawValue), running: \(s.client.localConfig.isRunning)
        Connection: \(s.controlMode.rawValue), restart: \(s.restartPolicy.rawValue)
        Interface: \(interface ?? "none"), binding: \(s.interfaceMode.rawValue)
        VPN port: \(text(vpnPort)), client port: \(text(clientPort)), listening: \(isListening.map { String($0) } ?? "unknown")
        Internet test: \(internetTest.map { "port \($0.port), reachable: \($0.reachable)" } ?? "none")
        Status: \(status.summary)
        Updates: \(Updater.shared.mode.rawValue)

        Log:
        \(Log.lastLines(40))
        """
    }
}
