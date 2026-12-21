import SwiftUI
import AppKit

/// First launch: choose the VPN and the client before anything is changed.
@MainActor
enum Setup {
    static var isDone: Bool { UserDefaults.standard.bool(forKey: Keys.setupDone) }

    static func markDone() { UserDefaults.standard.set(true, forKey: Keys.setupDone) }

    /// Call first thing at launch: people updating from an older version
    /// already have their settings and skip the setup.
    static func prepare() {
        let d = UserDefaults.standard
        guard d.object(forKey: Keys.setupDone) == nil else { return }
        let isUpdate = d.object(forKey: Updater.lastVersionKey) != nil || d.object(forKey: Keys.provider) != nil
        d.set(isUpdate, forKey: Keys.setupDone)
    }

    /// Best guess from the apps installed on this Mac.
    static func suggestedSettings() -> AppSettings {
        var settings = AppSettings.load()
        func installed(_ id: String) -> Bool {
            NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) != nil
        }
        if let running = ClientKind.allCases.first(where: { $0.localConfig.isRunning }) {
            settings.client = running
        } else if let found = ClientKind.allCases.first(where: { installed($0.bundleIdentifier) }) {
            settings.client = found
        }
        if PIA.toolPath != nil, !installed("ch.protonvpn.mac") {
            settings.provider = .pia
        }
        return settings
    }
}

@MainActor
enum SetupWindow {
    private static var window: NSWindow?

    static func show() {
        if window == nil {
            let new = NSWindow(contentViewController: NSHostingController(
                rootView: SetupView { close() }.environmentObject(SyncEngine.shared)))
            new.title = "VPN Port Sync"
            new.styleMask = [.titled, .closable]
            new.isReleasedWhenClosed = false
            new.center()
            window = new
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    static func close() {
        window?.close()
        window = nil
    }
}

struct SetupView: View {
    @EnvironmentObject var engine: SyncEngine
    let close: () -> Void

    @State private var draft = Setup.suggestedSettings()
    @State private var finished = false

    init(close: @escaping () -> Void) {
        self.close = close
    }

    var body: some View {
        Form {
            Section {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Welcome to VPN Port Sync").font(.title2).bold()
                    Text("It gives your torrent client the port your VPN forwards to you, each time it changes.")
                        .foregroundStyle(.secondary)
                }
            }

            Section {
                ProviderFields(draft: $draft)
                Picker("Torrent client", selection: $draft.client) {
                    ForEach(ClientKind.allCases) { Text($0.label).tag($0) }
                }
                Picker("If the port changes while it is open", selection: $draft.restartPolicy) {
                    ForEach(RestartPolicy.allCases) { Text($0.label).tag($0) }
                }
                LoginItemToggle()
            }
            .disabled(finished)

            if finished {
                Section {
                    Label(engine.status.summary, systemImage: engine.symbolName)
                    LabeledContent("VPN port", value: engine.vpnPort.map { String($0) } ?? "—")
                    Text("The app stays in the menu bar. More options in its settings.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            HStack {
                Spacer()
                if finished {
                    Button("Change") { finished = false }
                    Button("Done", action: close).keyboardShortcut(.defaultAction)
                } else {
                    Button("Start") {
                        draft.save()
                        Setup.markDone()
                        finished = true
                        Notifier.shared.requestAuthorization()
                        engine.reload()
                    }
                    .keyboardShortcut(.defaultAction)
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 480)
        .fixedSize(horizontal: false, vertical: true)
    }
}
