import Foundation

/// How the forwarded port is obtained.
enum Provider: String, CaseIterable, Identifiable {
    case proton         // NAT-PMP on 10.2.0.1
    case pia            // Private Internet Access, through piactl
    case natpmp         // NAT-PMP on a custom gateway
    case staticPort     // fixed port given by the VPN (AirVPN, Windscribe…)

    var id: String { rawValue }

    var label: String {
        switch self {
        case .proton: return String(localized: "Proton VPN (NAT-PMP)")
        case .pia: return String(localized: "Private Internet Access")
        case .natpmp: return String(localized: "Other VPN with NAT-PMP")
        case .staticPort: return String(localized: "Fixed port (AirVPN, Windscribe…)")
        }
    }

    var usesNATPMP: Bool { self == .proton || self == .natpmp }

    /// Longest wait between two checks: NAT-PMP mappings last 60 s and must
    /// be renewed before they expire.
    var maximumInterval: Int { usesNATPMP ? 45 : 600 }
}

/// Which network interface qBittorrent is bound to.
enum InterfaceMode: String, CaseIterable, Identifiable {
    case auto, manual, off

    var id: String { rawValue }

    var label: String {
        switch self {
        case .auto: return String(localized: "Automatic (VPN interface)")
        case .manual: return String(localized: "Fixed name")
        case .off: return String(localized: "Don’t change")
        }
    }
}

/// What to do when the port changes while the client is open (settings-file mode).
enum RestartPolicy: String, CaseIterable, Identifiable {
    case automatic, ask, never

    var id: String { rawValue }

    var label: String {
        switch self {
        case .automatic: return String(localized: "Restart it automatically")
        case .ask: return String(localized: "Ask me first")
        case .never: return String(localized: "Never restart it")
        }
    }
}

enum Keys {
    static let provider = "provider"
    static let gateway = "gateway"
    static let staticPort = "staticPort"
    static let client = "client"
    static let controlMode = "controlMode"
    static let restartClient = "restartClient"      // before 0.6.0
    static let restartPolicy = "restartPolicy"
    static let qbURL = "qbURL"
    static let qbUser = "qbUser"
    static let trURL = "trURL"
    static let trUser = "trUser"
    static let interfaceMode = "interfaceMode"
    static let interfaceName = "interfaceName"
    static let interval = "interval"
    static let notify = "notify"
    static let setupDone = "setupDone"
}

/// Snapshot of the user's settings, read from UserDefaults. The settings
/// window edits a copy, which only takes effect once saved.
struct AppSettings: Equatable {
    var provider: Provider
    var gateway: String
    var staticPort: Int
    var client: ClientKind
    var controlMode: ControlMode
    var restartPolicy: RestartPolicy
    var qbURL: String
    var qbUser: String
    var trURL: String
    var trUser: String
    var interfaceMode: InterfaceMode
    var interfaceName: String
    var interval: Int
    var notify: Bool

    static func registerDefaults() {
        let d = UserDefaults.standard
        d.register(defaults: [
            Keys.provider: Provider.proton.rawValue,
            Keys.gateway: "10.2.0.1",
            Keys.staticPort: 0,
            Keys.client: ClientKind.qbittorrent.rawValue,
            Keys.controlMode: ControlMode.settingsFile.rawValue,
            Keys.qbURL: "http://127.0.0.1:8080",
            Keys.qbUser: "",
            Keys.trURL: "http://127.0.0.1:9091",
            Keys.trUser: "",
            Keys.interfaceMode: InterfaceMode.auto.rawValue,
            Keys.interfaceName: "",
            Keys.interval: 45,
            Keys.notify: true
        ])
        // 0.5.x had an on/off switch: off now means "never".
        if d.string(forKey: Keys.restartPolicy) == nil, d.object(forKey: Keys.restartClient) != nil {
            d.set((d.bool(forKey: Keys.restartClient) ? RestartPolicy.automatic : .never).rawValue,
                  forKey: Keys.restartPolicy)
        }
    }

    static func load() -> AppSettings {
        let d = UserDefaults.standard
        return AppSettings(
            provider: Provider(rawValue: d.string(forKey: Keys.provider) ?? "") ?? .proton,
            gateway: d.string(forKey: Keys.gateway) ?? "10.2.0.1",
            staticPort: d.integer(forKey: Keys.staticPort),
            client: ClientKind(rawValue: d.string(forKey: Keys.client) ?? "") ?? .qbittorrent,
            controlMode: ControlMode(rawValue: d.string(forKey: Keys.controlMode) ?? "") ?? .settingsFile,
            restartPolicy: RestartPolicy(rawValue: d.string(forKey: Keys.restartPolicy) ?? "") ?? .automatic,
            qbURL: d.string(forKey: Keys.qbURL) ?? "http://127.0.0.1:8080",
            qbUser: d.string(forKey: Keys.qbUser) ?? "",
            trURL: d.string(forKey: Keys.trURL) ?? "http://127.0.0.1:9091",
            trUser: d.string(forKey: Keys.trUser) ?? "",
            interfaceMode: InterfaceMode(rawValue: d.string(forKey: Keys.interfaceMode) ?? "") ?? .auto,
            interfaceName: d.string(forKey: Keys.interfaceName) ?? "",
            interval: d.integer(forKey: Keys.interval),
            notify: d.bool(forKey: Keys.notify)
        )
    }

    func save() {
        let d = UserDefaults.standard
        d.set(provider.rawValue, forKey: Keys.provider)
        d.set(gateway, forKey: Keys.gateway)
        d.set(staticPort, forKey: Keys.staticPort)
        d.set(client.rawValue, forKey: Keys.client)
        d.set(controlMode.rawValue, forKey: Keys.controlMode)
        d.set(restartPolicy.rawValue, forKey: Keys.restartPolicy)
        d.set(qbURL, forKey: Keys.qbURL)
        d.set(qbUser, forKey: Keys.qbUser)
        d.set(trURL, forKey: Keys.trURL)
        d.set(trUser, forKey: Keys.trUser)
        d.set(interfaceMode.rawValue, forKey: Keys.interfaceMode)
        d.set(interfaceName, forKey: Keys.interfaceName)
        d.set(interval, forKey: Keys.interval)
        d.set(notify, forKey: Keys.notify)
    }

    var clientURL: String { client == .qbittorrent ? qbURL : trURL }
    var clientUser: String { client == .qbittorrent ? qbUser : trUser }

    /// True when the client is controlled on another machine.
    var usesRemoteClient: Bool {
        controlMode == .webUI
            && !["127.0.0.1", "localhost", "::1", "[::1]"].contains(URL(string: clientURL)?.host ?? "")
    }

    /// Gateway used for NAT-PMP, or nil for the other providers.
    var natpmpGateway: String? {
        switch provider {
        case .proton: return "10.2.0.1"
        case .natpmp: return gateway.trimmingCharacters(in: .whitespaces)
        case .pia, .staticPort: return nil
        }
    }

    /// Interface qBittorrent should be bound to, or nil to leave it alone.
    func wantedInterface(vpn: String) -> String? {
        guard client.canBindInterface else { return nil }
        switch interfaceMode {
        case .auto: return vpn
        case .manual: return interfaceName.isEmpty ? nil : interfaceName
        case .off: return nil
        }
    }

    /// Seconds between two syncs.
    var effectiveInterval: TimeInterval {
        TimeInterval(min(max(15, interval), provider.maximumInterval))
    }
}
