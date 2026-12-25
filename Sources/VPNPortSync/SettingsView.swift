import SwiftUI
import AppKit
import ServiceManagement

/// What the settings window is editing. Applied only once saved.
@MainActor
final class SettingsModel: ObservableObject {
    static let shared = SettingsModel()

    @Published var draft = AppSettings.load()
    @Published var password = ""
    @Published private var stored = AppSettings.load()
    @Published private var storedPassword = ""

    var isDirty: Bool { draft != stored || password != storedPassword }

    /// Back to what is saved.
    func reload() {
        stored = AppSettings.load()
        draft = stored
        loadPassword()
    }

    func loadPassword() {
        storedPassword = Keychain.readPassword(for: draft.client)
        password = storedPassword
    }

    func save() {
        if password != storedPassword {
            Keychain.savePassword(password, for: draft.client)
            storedPassword = password
        }
        draft.save()
        stored = draft
        Setup.markDone()
        SyncEngine.shared.reload()
    }

    /// Asks what to do with unsaved changes, if there are any.
    func offerToSave() {
        guard isDirty else { return }
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = String(localized: "Save your changes?")
        alert.informativeText = String(localized: "The settings were changed but not saved. Without saving, VPN Port Sync keeps the old ones.")
        alert.addButton(withTitle: String(localized: "Save and Sync"))
        alert.addButton(withTitle: String(localized: "Don’t Save"))
        if alert.runModal() == .alertFirstButtonReturn {
            save()
        } else {
            reload()
        }
    }
}

/// Marks the settings window as edited (dot in its close button) and offers
/// to save when it closes with unsaved changes.
struct SettingsWindowWatcher: NSViewRepresentable {
    let isDirty: Bool

    func makeNSView(context: Context) -> WatcherView { WatcherView() }

    func updateNSView(_ view: WatcherView, context: Context) {
        view.window?.isDocumentEdited = isDirty
    }

    final class WatcherView: NSView {
        private var observer: NSObjectProtocol?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let observer { NotificationCenter.default.removeObserver(observer) }
            observer = nil
            guard let window else { return }
            observer = NotificationCenter.default.addObserver(
                forName: NSWindow.willCloseNotification, object: window, queue: nil
            ) { _ in
                // Once the window is closed, and from the run loop: a dialog
                // opened inside a task would hold back the next syncs.
                RunLoop.main.perform {
                    MainActor.assumeIsolated { SettingsModel.shared.offerToSave() }
                }
            }
        }
    }
}

struct SettingsView: View {
    @EnvironmentObject var engine: SyncEngine
    @EnvironmentObject var updater: Updater
    @AppStorage(Updater.modeKey) private var updateMode = UpdateMode.automatic.rawValue

    @ObservedObject private var model = SettingsModel.shared

    var body: some View {
        VStack(spacing: 0) {
            form
            Divider()
            saveBar
        }
        // Fixed height: the form scrolls, the save bar always stays in sight.
        .frame(width: 480, height: min(640, (NSScreen.main?.visibleFrame.height ?? 760) - 120))
        .background(SettingsWindowWatcher(isDirty: model.isDirty))
        .onAppear {
            if !model.isDirty { model.reload() }
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    private var saveBar: some View {
        HStack(spacing: 10) {
            if model.isDirty {
                Label("Changes not saved", systemImage: "exclamationmark.circle.fill")
                    .foregroundStyle(.orange)
            } else {
                Label("Settings saved", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            }
            Spacer()
            if model.isDirty {
                Button("Revert") { model.reload() }
            }
            Button {
                model.save()
            } label: {
                Label("Save and Sync", systemImage: "checkmark")
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.defaultAction)
            .disabled(!model.isDirty)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }

    private var form: some View {
        Form {
            Section("VPN") {
                ProviderFields(draft: $model.draft)
            }

            Section("Torrent client") {
                Picker("Client", selection: $model.draft.client) {
                    ForEach(ClientKind.allCases) { Text($0.label).tag($0) }
                }
                .onChange(of: model.draft.client) { _ in
                    model.loadPassword()
                }
                Picker("Connection", selection: $model.draft.controlMode) {
                    ForEach(ControlMode.allCases) { Text($0.label).tag($0) }
                }
                if model.draft.controlMode == .settingsFile {
                    Picker("If the port changes", selection: $model.draft.restartPolicy) {
                        ForEach(RestartPolicy.allCases) { Text($0.label).tag($0) }
                    }
                    caption("The port is written into \(model.draft.client.label)'s settings while it is closed, so it has to restart to use a new one. It takes a few seconds.")
                } else if model.draft.client == .qbittorrent {
                    TextField("Address", text: $model.draft.qbURL, prompt: Text(verbatim: "http://127.0.0.1:8080"))
                    TextField("Username", text: $model.draft.qbUser, prompt: Text("optional"))
                    SecureField("Password", text: $model.password, prompt: Text("optional"))
                    caption("Leave empty if “Bypass authentication for clients on localhost” is enabled in qBittorrent.")
                } else {
                    TextField("Address", text: $model.draft.trURL, prompt: Text(verbatim: "http://127.0.0.1:9091"))
                    TextField("Username", text: $model.draft.trUser, prompt: Text("optional"))
                    SecureField("Password", text: $model.password, prompt: Text("optional"))
                    caption("Enable remote access in \(model.draft.client.label)'s settings (Remote tab).")
                }
            }

            if model.draft.client.canBindInterface {
                Section("Network interface") {
                    Picker("Bind qBittorrent to", selection: $model.draft.interfaceMode) {
                        ForEach(InterfaceMode.allCases) { Text($0.label).tag($0) }
                    }
                    if model.draft.interfaceMode == .manual {
                        TextField("Interface name", text: $model.draft.interfaceName, prompt: Text(verbatim: "utun4"))
                    }
                }
            }

            Section("General") {
                Stepper("Check every \(shownInterval) s",
                        value: Binding(get: { shownInterval }, set: { model.draft.interval = $0 }),
                        in: 15...model.draft.provider.maximumInterval, step: 15)
                if model.draft.provider.usesNATPMP {
                    caption("45 s at most with this VPN: it closes the port after 60 s without a renewal.")
                }
                Toggle("Notifications", isOn: $model.draft.notify)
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
        }
        .formStyle(.grouped)
    }

    private var shownInterval: Int { min(max(15, model.draft.interval), model.draft.provider.maximumInterval) }

    private func caption(_ text: LocalizedStringKey) -> some View {
        Text(text).font(.caption).foregroundStyle(.secondary)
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
            // Text rather than a number format, which only counts once the field is left.
            TextField("Forwarded port", text: Binding(
                get: { draft.staticPort == 0 ? "" : String(draft.staticPort) },
                set: { draft.staticPort = Int($0.filter(\.isASCII).filter(\.isNumber).prefix(5)) ?? 0 }
            ), prompt: Text(verbatim: "51820"))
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
