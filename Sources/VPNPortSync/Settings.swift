import Foundation

/// How the forwarded port is obtained.
enum Provider: String, CaseIterable, Identifiable {
    case proton         // NAT-PMP on 10.2.0.1
    case natpmp         // NAT-PMP on a custom gateway
    case staticPort     // fixed port given by the VPN (AirVPN, Windscribe…)

    var id: String { rawValue }

    var label: String {
        switch self {
        case .proton: return String(localized: "Proton VPN (NAT-PMP)")
        case .natpmp: return String(localized: "Other VPN with NAT-PMP")
        case .staticPort: return String(localized: "Fixed port (AirVPN, Windscribe…)")
        }
    }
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

enum Keys {
    static let provider = "provider"
    static let gateway = "gateway"
    static let staticPort = "staticPort"
    static let client = "client"
    static let controlMode = "controlMode"
    static let restartClient = "restartClient"
    static let qbURL = "qbURL"
    static let qbUser = "qbUser"
    static let trURL = "trURL"
    static let trUser = "trUser"
    static let interfaceMode = "interfaceMode"
    static let interfaceName = "interfaceName"
    static let interval = "interval"
    static let notify = "notify"
}

/// Snapshot of the user's settings, read from UserDefaults.
struct AppSettings {
    var provider: Provider
    var gateway: String
    var staticPort: Int
    var client: ClientKind
    var controlMode: ControlMode
    var restartClient: Bool
    var qbURL: String
    var qbUser: String
    var trURL: String
    var trUser: String
    var interfaceMode: InterfaceMode
    var interfaceName: String
    var interval: Int
    var notify: Bool

    static func registerDefaults() {
        UserDefaults.standard.register(defaults: [
            Keys.provider: Provider.proton.rawValue,
            Keys.gateway: "10.2.0.1",
            Keys.staticPort: 0,
            Keys.client: ClientKind.qbittorrent.rawValue,
            Keys.controlMode: ControlMode.settingsFile.rawValue,
            Keys.restartClient: true,
            Keys.qbURL: "http://127.0.0.1:8080",
            Keys.qbUser: "",
            Keys.trURL: "http://127.0.0.1:9091",
            Keys.trUser: "",
            Keys.interfaceMode: InterfaceMode.auto.rawValue,
            Keys.interfaceName: "",
            Keys.interval: 45,
            Keys.notify: true
        ])
    }

    static func load() -> AppSettings {
        let d = UserDefaults.standard
        return AppSettings(
            provider: Provider(rawValue: d.string(forKey: Keys.provider) ?? "") ?? .proton,
            gateway: d.string(forKey: Keys.gateway) ?? "10.2.0.1",
            staticPort: d.integer(forKey: Keys.staticPort),
            client: ClientKind(rawValue: d.string(forKey: Keys.client) ?? "") ?? .qbittorrent,
            controlMode: ControlMode(rawValue: d.string(forKey: Keys.controlMode) ?? "") ?? .settingsFile,
            restartClient: d.bool(forKey: Keys.restartClient),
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

    var clientURL: String { client == .qbittorrent ? qbURL : trURL }
    var clientUser: String { client == .qbittorrent ? qbUser : trUser }

    /// Gateway used for NAT-PMP, or nil for fixed-port providers.
    var natpmpGateway: String? {
        switch provider {
        case .proton: return "10.2.0.1"
        case .natpmp: return gateway.trimmingCharacters(in: .whitespaces)
        case .staticPort: return nil
        }
    }

    /// Seconds between two syncs. NAT-PMP mappings last 60 s, so renew before.
    var effectiveInterval: TimeInterval {
        let base = max(15, interval)
        return TimeInterval(natpmpGateway == nil ? base : min(base, 45))
    }
}
