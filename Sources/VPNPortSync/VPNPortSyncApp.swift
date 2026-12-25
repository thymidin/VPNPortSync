import SwiftUI
import AppKit

@main
struct VPNPortSyncApp: App {
    @StateObject private var engine = SyncEngine.shared
    @StateObject private var updater = Updater.shared

    init() {
        // Created at launch, not when the menu is first opened, so the
        // automatic update check runs even if the menu is never clicked.
        Setup.prepare()
        Notifier.shared.setUp()
        _ = SyncEngine.shared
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
        if let listening = engine.isListening {
            Text(listening ? LocalizedStringKey("Port open on this Mac: yes") : LocalizedStringKey("Port open on this Mac: no"))
        }
        if let test = engine.internetTest, test.port == engine.vpnPort {
            Text(test.reachable
                 ? LocalizedStringKey("Reachable from the internet: yes (\(timeText(test.date)))")
                 : LocalizedStringKey("Reachable from the internet: no (\(timeText(test.date)))"))
        }
        Text("Interface: \(engine.interface ?? "—")")
        Text("Last sync: \(lastSyncText)")
        Divider()
        if engine.status == .setupNeeded {
            Button("Finish Setup…") { SetupWindow.show() }
        }
        if engine.pendingRestart != nil {
            Button("Restart \(AppSettings.load().client.label) Now") { engine.restartClientNow() }
        }
        Button("Sync Now") { Task { await engine.syncNow() } }
            .keyboardShortcut("r")
        Button(engine.isTestingPort ? LocalizedStringKey("Testing…") : LocalizedStringKey("Test from the Internet")) {
            Task { await engine.testFromInternet() }
        }
        .disabled(engine.vpnPort == nil || engine.isPaused || engine.isTestingPort)
        Button("Copy VPN Port") {
            if let port = engine.vpnPort {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(String(port), forType: .string)
            }
        }
        .keyboardShortcut("c")
        .disabled(engine.vpnPort == nil)
        Button(engine.isPaused ? LocalizedStringKey("Resume") : LocalizedStringKey("Pause")) { engine.togglePause() }
        Button("Show Log") { NSWorkspace.shared.open(Log.url) }
        Button("Copy Diagnostics") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(engine.diagnostics(), forType: .string)
        }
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
        Button("Quit VPN Port Sync") {
            // Never leave the torrent client closed halfway through a restart.
            SettingsModel.shared.offerToSave()
            Task {
                await engine.waitForClientRestart()
                NSApp.terminate(nil)
            }
        }
            .keyboardShortcut("q")
    }

    private func timeText(_ date: Date) -> String {
        DateFormatter.localizedString(from: date, dateStyle: .none, timeStyle: .short)
    }

    private var lastSyncText: String {
        guard let date = engine.lastSync else { return String(localized: "never") }
        let formatter = DateFormatter()
        formatter.timeStyle = .medium
        formatter.dateStyle = .none
        return formatter.string(from: date)
    }
}

