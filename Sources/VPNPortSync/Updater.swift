import Foundation
import AppKit
import CryptoKit

/// What the app does about new releases.
enum UpdateMode: String, CaseIterable, Identifiable {
    case automatic   // download, install and restart by itself
    case notify      // check daily and show a notification
    case manual      // never check on its own

    var id: String { rawValue }

    var label: String {
        switch self {
        case .automatic: return String(localized: "Install automatically")
        case .notify: return String(localized: "Notify me only")
        case .manual: return String(localized: "Manual (never check on its own)")
        }
    }
}

/// Self-updater based on GitHub releases: checks the latest release, downloads
/// VPNPortSync.zip over HTTPS, verifies its SHA-256, swaps the app and relaunches.
@MainActor
final class Updater: ObservableObject {
    static let repository = "thymidin/VPNPortSync"
    static let autoUpdateKey = "autoUpdate"      // before 0.5.0
    static let modeKey = "updateMode"
    static let notifiedVersionKey = "notifiedUpdateVersion"
    static let failedVersionKey = "failedUpdateVersion"
    static let lastVersionKey = "lastRunVersion"
    static let shared = Updater()

    enum State: Equatable {
        case idle
        case checking
        case upToDate
        case available(String)
        case installing(String)
        case failed(String)
    }

    struct Release {
        let version: String
        let zipURL: URL
        let checksumURL: URL?
    }

    enum Failure: LocalizedError {
        case network(String)
        case noAsset
        case checksumMismatch
        case badArchive
        case notWritable(String)

        var errorDescription: String? {
            switch self {
            case .network(let m): return String(localized: "Could not reach GitHub (\(m))")
            case .noAsset: return String(localized: "The latest release has no VPNPortSync.zip")
            case .checksumMismatch: return String(localized: "The downloaded update is corrupted (checksum mismatch)")
            case .badArchive: return String(localized: "The downloaded update could not be opened")
            case .notWritable(let path): return String(localized: "No permission to replace the app in \(path). Move VPN Port Sync to Applications.")
            }
        }
    }

    @Published private(set) var state: State = .idle
    private var latest: Release?
    private var timer: Timer?
    private var lastBackgroundCheck = Date.distantPast

    var currentVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
    }

    var mode: UpdateMode {
        UpdateMode(rawValue: UserDefaults.standard.string(forKey: Self.modeKey) ?? "") ?? .automatic
    }

    init() {
        let defaults = UserDefaults.standard
        // 0.3.x/0.4.x had an on/off switch: off now means "notify only".
        if defaults.string(forKey: Self.modeKey) == nil, defaults.object(forKey: Self.autoUpdateKey) != nil {
            defaults.set(defaults.bool(forKey: Self.autoUpdateKey) ? UpdateMode.automatic.rawValue
                                                                    : UpdateMode.notify.rawValue,
                         forKey: Self.modeKey)
        }
        Task { @MainActor [weak self] in self?.start() }
    }

    private func start() {
        announceUpdateIfNeeded()
        if mode != .manual, Setup.isDone { Notifier.shared.requestAuthorization() }
        // Check shortly after launch, then once a day. Timers stop while the
        // Mac sleeps, so look every hour and on wake whether a day has passed.
        timer = Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in await self?.dailyCheck() }
        }
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 30_000_000_000)  // network back
                await self?.dailyCheck()
            }
        }
        Task {
            try? await Task.sleep(nanoseconds: 10_000_000_000)
            await backgroundCheck()
        }
    }

    private func dailyCheck() async {
        guard Date().timeIntervalSince(lastBackgroundCheck) > 23.5 * 3600 else { return }
        await backgroundCheck()
    }

    /// After an update, tells the user which version is now running.
    private func announceUpdateIfNeeded() {
        let defaults = UserDefaults.standard
        let previous = defaults.string(forKey: Self.lastVersionKey)
        defaults.set(currentVersion, forKey: Self.lastVersionKey)
        guard let previous, previous != currentVersion,
              Self.isNewer(currentVersion, than: previous) else { return }
        Notifier.shared.send(String(localized: "VPN Port Sync updated"),
                             String(localized: "Version \(currentVersion) is installed."))
    }

    // MARK: - Checking

    /// Scheduled check, depending on the update mode.
    func backgroundCheck() async {
        // Not during the first setup: an update would restart the app.
        guard mode != .manual, Setup.isDone else { return }
        guard await check() else { return }  // offline: try again in an hour
        lastBackgroundCheck = Date()
        guard case .available(let version) = state else { return }
        switch mode {
        case .automatic:
            await install(silently: true)
        case .notify:
            // One notification per new version.
            let defaults = UserDefaults.standard
            guard defaults.string(forKey: Self.notifiedVersionKey) != version else { return }
            defaults.set(version, forKey: Self.notifiedVersionKey)
            Notifier.shared.send(String(localized: "VPN Port Sync \(version) is available"),
                                 String(localized: "Open the menu and choose Install Update."),
                                 identifier: "update-\(version)")
        case .manual:
            break
        }
    }

    /// Check started from the menu or the settings: reports the result in a dialog.
    func userCheck() async {
        let ok = await check()
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        switch state {
        case .available(let version) where ok:
            alert.messageText = String(localized: "VPN Port Sync \(version) is available")
            alert.informativeText = String(localized: "You have version \(currentVersion). The app will restart after the update.")
            alert.addButton(withTitle: String(localized: "Install and Restart"))
            alert.addButton(withTitle: String(localized: "Later"))
            if alert.runModal() == .alertFirstButtonReturn {
                await install()
            }
        case .upToDate:
            alert.messageText = String(localized: "VPN Port Sync is up to date")
            alert.informativeText = String(localized: "Version \(currentVersion) is the latest.")
            alert.runModal()
        case .failed(let message):
            alert.alertStyle = .warning
            alert.messageText = String(localized: "Update check failed")
            alert.informativeText = message
            alert.runModal()
        default:
            break
        }
    }

    /// Returns false when the check itself failed.
    @discardableResult
    private func check() async -> Bool {
        guard state != .checking else { return false }
        if case .installing = state { return false }
        state = .checking
        do {
            let release = try await fetchLatestRelease()
            latest = release
            state = Self.isNewer(release.version, than: currentVersion) ? .available(release.version) : .upToDate
            return true
        } catch {
            state = .failed(error.localizedDescription)
            return false
        }
    }

    private func fetchLatestRelease() async throws -> Release {
        var request = URLRequest(url: URL(string: "https://api.github.com/repos/\(Self.repository)/releases/latest")!)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("VPNPortSync/\(currentVersion)", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 15
        let data: Data
        do {
            (data, _) = try await URLSession.shared.data(for: request)
        } catch {
            throw Failure.network(error.localizedDescription)
        }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tag = json["tag_name"] as? String,
              let assets = json["assets"] as? [[String: Any]] else {
            throw Failure.network(String(localized: "invalid response"))
        }
        func asset(_ name: String) -> URL? {
            assets.first { $0["name"] as? String == name }
                .flatMap { $0["browser_download_url"] as? String }
                .flatMap(URL.init(string:))
        }
        guard let zip = asset("VPNPortSync.zip") else { throw Failure.noAsset }
        let version = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
        return Release(version: version, zipURL: zip, checksumURL: asset("VPNPortSync.zip.sha256"))
    }

    /// Numeric comparison of "1.2.3" versions; suffixes such as "-dev" count as older.
    static func isNewer(_ candidate: String, than current: String) -> Bool {
        func parts(_ v: String) -> [Int] {
            let core = v.split(separator: "-").first.map(String.init) ?? v
            return core.split(separator: ".").map { Int($0) ?? 0 }
        }
        let a = parts(candidate), b = parts(current)
        for i in 0..<max(a.count, b.count) {
            let x = i < a.count ? a[i] : 0
            let y = i < b.count ? b[i] : 0
            if x != y { return x > y }
        }
        return current.contains("-") && !candidate.contains("-")
    }

    // MARK: - Installing

    /// `silently`: started by the app itself, so a failure is only notified, once per version.
    func install(silently: Bool = false) async {
        guard let release = latest else { return }
        if case .installing = state { return }
        state = .installing(release.version)
        do {
            let newApp = try await download(release)
            // The app must not quit while the torrent client is closed for a restart.
            await SyncEngine.shared.waitForClientRestart()
            try relaunch(replacingWith: newApp)
        } catch {
            state = .failed(error.localizedDescription)
            if silently {
                let defaults = UserDefaults.standard
                guard defaults.string(forKey: Self.failedVersionKey) != release.version else { return }
                defaults.set(release.version, forKey: Self.failedVersionKey)
                Notifier.shared.send(String(localized: "Update failed"), error.localizedDescription)
                return
            }
            NSApp.activate(ignoringOtherApps: true)
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = String(localized: "Update failed")
            alert.informativeText = error.localizedDescription
            alert.runModal()
        }
    }

    /// Downloads and unpacks the update, returns the new .app in a temporary folder.
    private func download(_ release: Release) async throws -> URL {
        let work = FileManager.default.temporaryDirectory
            .appendingPathComponent("VPNPortSync-update-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        let zip = work.appendingPathComponent("VPNPortSync.zip")

        do {
            let (tmp, _) = try await URLSession.shared.download(from: release.zipURL)
            try FileManager.default.moveItem(at: tmp, to: zip)
        } catch {
            throw Failure.network(error.localizedDescription)
        }

        if let checksumURL = release.checksumURL {
            let (data, _) = try await URLSession.shared.data(from: checksumURL)
            let expected = String(decoding: data, as: UTF8.self)
                .split(whereSeparator: { $0 == " " || $0 == "\n" }).first.map(String.init)?.lowercased() ?? ""
            let actual = SHA256.hash(data: try Data(contentsOf: zip))
                .map { String(format: "%02x", $0) }.joined()
            guard !expected.isEmpty, expected == actual else { throw Failure.checksumMismatch }
        }

        let status = await Task.detached { () -> Int32 in
            let unzip = Process()
            unzip.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
            unzip.arguments = ["-x", "-k", zip.path, work.path]
            do { try unzip.run() } catch { return -1 }
            unzip.waitUntilExit()
            return unzip.terminationStatus
        }.value
        let app = work.appendingPathComponent("VPNPortSync.app")
        guard status == 0, FileManager.default.fileExists(atPath: app.appendingPathComponent("Contents/Info.plist").path) else {
            throw Failure.badArchive
        }
        return app
    }

    /// Hands over to a small shell script that waits for this process to quit,
    /// swaps the bundles (restoring the old one on failure) and reopens the app.
    private func relaunch(replacingWith newApp: URL) throws {
        let current = Bundle.main.bundleURL
        let parent = current.deletingLastPathComponent()
        guard FileManager.default.isWritableFile(atPath: parent.path) else {
            throw Failure.notWritable(parent.path)
        }

        let script = """
        while kill -0 "$1" 2>/dev/null; do sleep 0.2; done
        rm -rf "$2.old"
        if mv "$2" "$2.old" && mv "$3" "$2"; then
          rm -rf "$2.old"
        else
          [ -e "$2" ] || mv "$2.old" "$2"
        fi
        xattr -dr com.apple.quarantine "$2" 2>/dev/null
        open "$2"
        """
        let helper = Process()
        helper.executableURL = URL(fileURLWithPath: "/bin/sh")
        helper.arguments = ["-c", script, "vpnportsync-updater",
                            String(ProcessInfo.processInfo.processIdentifier), current.path, newApp.path]
        try helper.run()
        NSApp.terminate(nil)
    }
}
