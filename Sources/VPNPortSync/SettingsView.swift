import SwiftUI
import AppKit
import ServiceManagement

struct SettingsView: View {
    @EnvironmentObject var engine: SyncEngine
    @EnvironmentObject var updater: Updater
    @AppStorage(Updater.modeKey) private var updateMode = UpdateMode.automatic.rawValue

    /// Edited here, applied only by "Save and Sync".
    @State private var draft = AppSettings.load()
    @State private var password = ""
    @State private var saved: AppSettings?
    @State private var savedPassword = ""

    var body: some View {
        Form {
            Section("VPN") {
                ProviderFields(draft: $draft)
            }

            Section("Torrent client") {
                Picker("Client", selection: $draft.client) {
                    ForEach(ClientKind.allCases) { Text($0.label).tag($0) }
                }
                .onChange(of: draft.client) { client in
                    password = Keychain.readPassword(for: client)
                    savedPassword = password
                }
                Picker("Connection", selection: $draft.controlMode) {
                    ForEach(ControlMode.allCases) { Text($0.label).tag($0) }
                }
                if draft.controlMode == .settingsFile {
                    Picker("If the port changes while it is open", selection: $draft.restartPolicy) {
                        ForEach(RestartPolicy.allCases) { Text($0.label).tag($0) }
                    }
                    caption("The port is written into \(draft.client.label)'s settings while it is closed, so it has to restart to use a new one. It takes a few seconds.")
                } else if draft.client == .qbittorrent {
                    TextField("Address", text: $draft.qbURL, prompt: Text(verbatim: "http://127.0.0.1:8080"))
                    TextField("Username", text: $draft.qbUser, prompt: Text("optional"))
                    SecureField("Password", text: $password, prompt: Text("optional"))
                    caption("Leave empty if “Bypass authentication for clients on localhost” is enabled in qBittorrent.")
                } else {
                    TextField("Address", text: $draft.trURL, prompt: Text(verbatim: "http://127.0.0.1:9091"))
                    TextField("Username", text: $draft.trUser, prompt: Text("optional"))
                    SecureField("Password", text: $password, prompt: Text("optional"))
                    caption("Enable remote access in \(draft.client.label)'s settings (Remote tab).")
                }
            }

            if draft.client.canBindInterface {
                Section("Network interface") {
                    Picker("Bind qBittorrent to", selection: $draft.interfaceMode) {
                        ForEach(InterfaceMode.allCases) { Text($0.label).tag($0) }
                    }
                    if draft.interfaceMode == .manual {
                        TextField("Interface name", text: $draft.interfaceName, prompt: Text(verbatim: "utun4"))
                    }
                }
            }

            Section("General") {
                Stepper("Check every \(shownInterval) s",
                        value: Binding(get: { shownInterval }, set: { draft.interval = $0 }),
                        in: 15...draft.provider.maximumInterval, step: 15)
                if draft.provider.usesNATPMP {
                    caption("45 s at most with this VPN: it closes the port after 60 s without a renewal.")
                }
                Toggle("Notifications", isOn: $draft.notify)
                LoginItemToggle()
            }

            Section("Updates") {
                Picker("When a new version is out", selection: $updateMode) {
                    ForEach(UpdateMode.allCases) { Text($0.label).tag($0.rawValue) }
                }
                .onChange(of: updateMode) { mode in
                    if mode != UpdateMode.manual.rawValue { Notifier.shared.requestAuthorization() }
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
                if saved == draft, savedPassword == password {
                    Text("Saved").foregroundStyle(.secondary)
                }
                Button("Save and Sync", action: save)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .formStyle(.grouped)
        .frame(width: 480)
        .onAppear {
            draft = AppSettings.load()
            password = Keychain.readPassword(for: draft.client)
            savedPassword = password
            saved = nil
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    private var shownInterval: Int { min(max(15, draft.interval), draft.provider.maximumInterval) }

    private func caption(_ text: LocalizedStringKey) -> some View {
        Text(text).font(.caption).foregroundStyle(.secondary)
    }

    private func save() {
        if password != Keychain.readPassword(for: draft.client) {
            Keychain.savePassword(password, for: draft.client)
        }
        draft.save()
        saved = draft
        savedPassword = password
        Setup.markDone()
        engine.reload()
    }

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
}

// MARK: - Shared with the setup window

struct ProviderFields: View {
    @Binding var draft: AppSettings

    var body: some View {
        Picker("Provider", selection: $draft.provider) {
            ForEach(Provider.allCases) { Text($0.label).tag($0) }
        }
        switch draft.provider {
        case .natpmp:
            TextField("NAT-PMP gateway", text: $draft.gateway, prompt: Text(verbatim: "10.2.0.1"))
        case .staticPort:
            TextField("Forwarded port", value: $draft.staticPort, format: .number.grouping(.never))
        case .proton:
            hint("Turn on port forwarding in Proton VPN and connect to a P2P server.")
        case .pia:
            hint("Turn on port forwarding in the Private Internet Access app, which must stay installed.")
        }
    }

    private func hint(_ text: LocalizedStringKey) -> some View {
        Text(text).font(.caption).foregroundStyle(.secondary)
    }
}

struct LoginItemToggle: View {
    @State private var enabled = SMAppService.mainApp.status == .enabled
    @State private var error: String?

    var body: some View {
        Toggle("Open at login", isOn: Binding(get: { enabled }, set: change))
        if let error {
            Text(error).font(.caption).foregroundStyle(.red)
        }
    }

    private func change(_ wanted: Bool) {
        do {
            if wanted {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            error = nil
        } catch let failure {
            error = String(localized: "Could not change login item: \(failure.localizedDescription)")
        }
        enabled = SMAppService.mainApp.status == .enabled
    }
}
