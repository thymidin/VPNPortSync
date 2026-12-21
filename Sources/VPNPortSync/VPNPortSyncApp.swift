import SwiftUI
import AppKit
import ServiceManagement

@main
struct VPNPortSyncApp: App {
    @StateObject private var engine = SyncEngine()
    @StateObject private var updater = Updater.shared

    init() {
        // Created at launch, not when the menu is first opened, so the
        // automatic update check runs even if the menu is never clicked.
        _ = Updater.shared
    }

    var body: some Scene {
        MenuBarExtra {
            MenuContent()
                .environmentObject(engine)
                .environmentObject(updater)
        } label: {
            Image(nsImage: statusImage(for: engine))
        }
        .menuBarExtraStyle(.menu)

        Settings {
            SettingsView()
                .environmentObject(engine)
                .environmentObject(updater)
        }
    }
}

// MARK: - Menu bar icon

/// Monochrome shield that follows the menu bar's appearance; the symbol
/// itself changes with the status (check, exclamation mark, cross).
@MainActor
func statusImage(for engine: SyncEngine) -> NSImage {
    let config = NSImage.SymbolConfiguration(pointSize: 15, weight: .regular)
    guard let base = NSImage(systemSymbolName: engine.symbolName, accessibilityDescription: "VPN Port Sync"),
          let image = base.withSymbolConfiguration(config) else { return NSImage() }
    image.isTemplate = true
    return image
}

// MARK: - Menu

struct MenuContent: View {
    @EnvironmentObject var engine: SyncEngine
    @EnvironmentObject var updater: Updater

    var body: some View {
        Text(engine.status.summary)
        Divider()
        Text("VPN port: \(engine.vpnPort.map { String($0) } ?? "—")")
        Text("Torrent client port: \(engine.clientPort.map { String($0) } ?? "—")")
        Text("Interface: \(engine.interface ?? "—")")
        Text("Last sync: \(lastSyncText)")
        Divider()
        Button("Sync Now") { Task { await engine.syncNow() } }
            .keyboardShortcut("r")
        Button("Copy VPN Port") {
            if let port = engine.vpnPort {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(String(port), forType: .string)
            }
        }
        .keyboardShortcut("c")
        .disabled(engine.vpnPort == nil)
        Button(engine.isPaused ? LocalizedStringKey("Resume") : LocalizedStringKey("Pause")) { engine.togglePause() }
        Button("Show Log") { NSWorkspace.shared.open(SyncEngine.logURL) }
        Divider()
        if case .available(let version) = updater.state {
            Button("Install Update \(version)…") { Task { await updater.install() } }
        } else if case .installing(let version) = updater.state {
            Text("Installing \(version)…")
        } else {
            Button("Check for Updates…") { Task { await updater.userCheck() } }
        }
        if #available(macOS 14.0, *) {
            SettingsLink { Text("Settings…") }
                .keyboardShortcut(",")
        } else {
            Button("Settings…") {
                NSApp.activate(ignoringOtherApps: true)
                NSApp.sendAction(Selector(("showPreferencesWindow:")), to: nil, from: nil)
            }
            .keyboardShortcut(",")
        }
        Button("Quit VPN Port Sync") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }

    private var lastSyncText: String {
        guard let date = engine.lastSync else { return String(localized: "never") }
        let formatter = DateFormatter()
        formatter.timeStyle = .medium
        formatter.dateStyle = .none
        return formatter.string(from: date)
    }
}

// MARK: - Settings

struct SettingsView: View {
    @EnvironmentObject var engine: SyncEngine
    @EnvironmentObject var updater: Updater
    @AppStorage(Updater.modeKey) private var updateMode = UpdateMode.automatic.rawValue

    @AppStorage(Keys.provider) private var provider = Provider.proton.rawValue
    @AppStorage(Keys.gateway) private var gateway = "10.2.0.1"
    @AppStorage(Keys.staticPort) private var staticPort = 0
    @AppStorage(Keys.client) private var client = ClientKind.qbittorrent.rawValue
    @AppStorage(Keys.controlMode) private var controlMode = ControlMode.settingsFile.rawValue
    @AppStorage(Keys.restartClient) private var restartClient = true
    @AppStorage(Keys.qbURL) private var qbURL = "http://127.0.0.1:8080"
    @AppStorage(Keys.qbUser) private var qbUser = ""
    @AppStorage(Keys.trURL) private var trURL = "http://127.0.0.1:9091"
    @AppStorage(Keys.trUser) private var trUser = ""
    @AppStorage(Keys.interfaceMode) private var interfaceMode = InterfaceMode.auto.rawValue
    @AppStorage(Keys.interfaceName) private var interfaceName = ""
    @AppStorage(Keys.interval) private var interval = 45
    @AppStorage(Keys.notify) private var notify = true

    @State private var password = ""
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var loginError: String?
    @State private var saved = false

    var body: some View {
        Form {
            Section("VPN") {
                Picker("Provider", selection: $provider) {
                    ForEach(Provider.allCases) { Text($0.label).tag($0.rawValue) }
                }
                if provider == Provider.natpmp.rawValue {
                    TextField("NAT-PMP gateway", text: $gateway, prompt: Text("10.2.0.1"))
                }
                if provider == Provider.staticPort.rawValue {
                    TextField("Forwarded port", value: $staticPort, format: .number.grouping(.never))
                }
            }

            Section("Torrent client") {
                Picker("Client", selection: $client) {
                    ForEach(ClientKind.allCases) { Text($0.label).tag($0.rawValue) }
                }
                .onChange(of: client) { _ in password = Keychain.readPassword(for: kind) }
                Picker("Connection", selection: $controlMode) {
                    ForEach(ControlMode.allCases) { Text($0.label).tag($0.rawValue) }
                }
                if controlMode == ControlMode.settingsFile.rawValue {
                    Toggle("Restart \(kind.label) when the port changes", isOn: $restartClient)
                    Text("The port is written into \(kind.label)'s settings while it is closed. If the VPN gives a new port while it is open, \(kind.label) is quit and reopened a few seconds later.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else if kind == .qbittorrent {
                    TextField("Address", text: $qbURL, prompt: Text("http://127.0.0.1:8080"))
                    TextField("Username", text: $qbUser, prompt: Text("optional"))
                    SecureField("Password", text: $password, prompt: Text("optional"))
                    Text("Leave empty if “Bypass authentication for clients on localhost” is enabled in qBittorrent.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    TextField("Address", text: $trURL, prompt: Text("http://127.0.0.1:9091"))
                    TextField("Username", text: $trUser, prompt: Text("optional"))
                    SecureField("Password", text: $password, prompt: Text("optional"))
                    Text("Enable remote access in \(kind.label)'s settings (Remote tab).")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            if client == ClientKind.qbittorrent.rawValue {
                Section("Network interface") {
                    Picker("Bind qBittorrent to", selection: $interfaceMode) {
                        ForEach(InterfaceMode.allCases) { Text($0.label).tag($0.rawValue) }
                    }
                    if interfaceMode == InterfaceMode.manual.rawValue {
                        TextField("Interface name", text: $interfaceName, prompt: Text("utun4"))
                    }
                }
            }

            Section("General") {
                Stepper("Check every \(interval) s", value: $interval, in: 15...600, step: 15)
                Toggle("Notifications", isOn: $notify)
                Toggle("Open at login", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { enabled in setLaunchAtLogin(enabled) }
                if let loginError {
                    Text(loginError).font(.caption).foregroundStyle(.red)
                }
            }

            Section("Updates") {
                Picker("When a new version is out", selection: $updateMode) {
                    ForEach(UpdateMode.allCases) { Text($0.label).tag($0.rawValue) }
                }
                LabeledContent("Current version", value: updater.currentVersion)
                HStack {
                    Text(updateStatus)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Check Now") { Task { await updater.userCheck() } }
                        .disabled(updater.state == .checking)
                }
            }

            HStack {
                Spacer()
                if saved {
                    Text("Saved").foregroundStyle(.secondary)
                }
                Button("Save and Sync") {
                    Keychain.savePassword(password, for: kind)
                    engine.reload()
                    saved = true
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .formStyle(.grouped)
        .frame(width: 480)
        .onAppear {
            password = Keychain.readPassword(for: kind)
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    private var kind: ClientKind { ClientKind(rawValue: client) ?? .qbittorrent }

    private var updateStatus: String {
        switch updater.state {
        case .idle: return String(localized: "Checked daily on GitHub")
        case .checking: return String(localized: "Checking…")
        case .upToDate: return String(localized: "Up to date")
        case .available(let v): return String(localized: "Version \(v) is available")
        case .installing(let v): return String(localized: "Installing \(v)…")
        case .failed(let m): return m
        }
    }

    private func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            loginError = nil
        } catch {
            loginError = String(localized: "Could not change login item: \(error.localizedDescription)")
            launchAtLogin = SMAppService.mainApp.status == .enabled
        }
    }
}
