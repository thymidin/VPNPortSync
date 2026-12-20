import SwiftUI
import AppKit
import ServiceManagement

@main
struct VPNPortSyncApp: App {
    @StateObject private var engine = SyncEngine()

    var body: some Scene {
        MenuBarExtra {
            MenuContent()
                .environmentObject(engine)
        } label: {
            Image(nsImage: statusImage(for: engine))
        }
        .menuBarExtraStyle(.menu)

        Settings {
            SettingsView()
                .environmentObject(engine)
        }
    }
}

// MARK: - Menu bar icon

/// Colored shield: menu bar images are monochrome templates unless told otherwise.
@MainActor
func statusImage(for engine: SyncEngine) -> NSImage {
    let color: NSColor?
    switch engine.status {
    case .ok: color = .systemGreen
    case .vpnDown, .warning: color = .systemOrange
    case .error: color = .systemRed
    case .starting, .paused: color = nil
    }
    var config = NSImage.SymbolConfiguration(pointSize: 15, weight: .regular)
    if let color {
        config = config.applying(NSImage.SymbolConfiguration(paletteColors: [color]))
    }
    guard let base = NSImage(systemSymbolName: engine.symbolName, accessibilityDescription: "VPN Port Sync"),
          let image = base.withSymbolConfiguration(config) else { return NSImage() }
    image.isTemplate = (color == nil)
    return image
}

// MARK: - Menu

struct MenuContent: View {
    @EnvironmentObject var engine: SyncEngine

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
        Button(engine.isPaused ? LocalizedStringKey("Resume") : LocalizedStringKey("Pause")) { engine.togglePause() }
        Button("Show Log") { NSWorkspace.shared.open(SyncEngine.logURL) }
        Divider()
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

    @AppStorage(Keys.provider) private var provider = Provider.proton.rawValue
    @AppStorage(Keys.gateway) private var gateway = "10.2.0.1"
    @AppStorage(Keys.staticPort) private var staticPort = 0
    @AppStorage(Keys.client) private var client = ClientKind.qbittorrent.rawValue
    @AppStorage(Keys.qbURL) private var qbURL = "http://127.0.0.1:8080"
    @AppStorage(Keys.qbUser) private var qbUser = ""
    @AppStorage(Keys.trURL) private var trURL = "http://127.0.0.1:9091"
    @AppStorage(Keys.trUser) private var trUser = ""
    @AppStorage(Keys.interfaceMode) private var interfaceMode = InterfaceMode.auto.rawValue
    @AppStorage(Keys.interfaceName) private var interfaceName = ""
    @AppStorage(Keys.interval) private var interval = 45
    @AppStorage(Keys.notify) private var notify = true

    @State private var qbPassword = Keychain.readPassword(for: .qbittorrent)
    @State private var trPassword = Keychain.readPassword(for: .transmission)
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
                if client == ClientKind.transmission.rawValue {
                    TextField("Address", text: $trURL, prompt: Text("http://127.0.0.1:9091"))
                    TextField("Username", text: $trUser, prompt: Text("optional"))
                    SecureField("Password", text: $trPassword, prompt: Text("optional"))
                    Text("Enable remote access in Transmission's settings (Remote tab).")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    TextField("Address", text: $qbURL, prompt: Text("http://127.0.0.1:8080"))
                    TextField("Username", text: $qbUser, prompt: Text("optional"))
                    SecureField("Password", text: $qbPassword, prompt: Text("optional"))
                    Text("Leave empty if “Bypass authentication for clients on localhost” is enabled in qBittorrent.")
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

            HStack {
                Spacer()
                if saved {
                    Text("Saved").foregroundStyle(.secondary)
                }
                Button("Save and Sync") {
                    Keychain.savePassword(qbPassword, for: .qbittorrent)
                    Keychain.savePassword(trPassword, for: .transmission)
                    engine.reload()
                    saved = true
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .formStyle(.grouped)
        .frame(width: 480)
        .onAppear { NSApp.activate(ignoringOtherApps: true) }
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
