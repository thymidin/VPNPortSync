# VPN Port Sync

A small macOS menu bar app that keeps the **listening port of qBittorrent or Transmission** in sync with the port your **VPN forwards** to you, and binds qBittorrent to the VPN interface so nothing leaks if the VPN drops.

Many VPNs (Proton VPN among them) give you a new forwarded port every time you reconnect. Without updating qBittorrent, incoming connections fail and you seed poorly. VPN Port Sync does it for you, every 45 seconds.

## Features

- Lives in the menu bar: status at a glance, current VPN port, qBittorrent port and interface
- **Proton VPN** out of the box (NAT-PMP on `10.2.0.1`)
- **Any NAT-PMP VPN** with a custom gateway
- **Fixed-port VPNs** (AirVPN, Windscribe…): enter the port once
- Works with **qBittorrent** (Web UI) and **Transmission** (remote access)
- Prepares qBittorrent while it is closed, so it starts with the right port and interface
- Binds qBittorrent to the VPN interface (`utunX`) automatically, or to a name you choose
- Notifications when the port changes or the VPN drops
- Open at login, log file in `~/Library/Logs/VPNPortSync.log`
- Built-in updates from GitHub releases, automatic or on demand
- English and French
- Universal app: Intel and Apple Silicon, macOS 13 Ventura or later
- No dependencies: NAT-PMP is built in, no `natpmpc` or Homebrew needed

## Install

1. Download `VPNPortSync.zip` from the [latest release](../../releases/latest) and unzip it.
2. Move **VPN Port Sync** to Applications.
3. The app is open source and not notarized by Apple, so macOS blocks it the first time. Open it once, then go to **System Settings > Privacy & Security**, scroll down and click **Open Anyway**. On macOS 15 Sequoia and later, right-click > Open no longer works for this.

   Or, in Terminal:
   ```bash
   xattr -dr com.apple.quarantine /Applications/VPNPortSync.app
   ```

## Set up qBittorrent

In qBittorrent, **Preferences > Web UI**:

- enable the Web UI, address `127.0.0.1`, port `8080`;
- tick **Bypass authentication for clients on localhost** (or enter your Web UI username and password in VPN Port Sync's settings).

Then, in **Preferences > Connection**, untick **Use UPnP / NAT-PMP port forwarding from my router**: with a VPN, the port to open is the VPN's, not your router's.

## Set up Transmission

In Transmission, **Settings > Remote**: tick **Enable remote access** (port `9091`). If you require a password there, enter it in VPN Port Sync's settings. Transmission can't be bound to an interface remotely, so only the port is synchronized.

## Set up your VPN

| VPN | In VPN Port Sync | On the VPN side |
|---|---|---|
| Proton VPN | Provider: *Proton VPN* | Connect to a P2P server and turn **Port forwarding** on (paid plans) |
| Other NAT-PMP VPN | Provider: *Other VPN with NAT-PMP*, enter its gateway | Enable port forwarding |
| AirVPN, Windscribe… | Provider: *Fixed port*, enter the port | Create the forwarded port in your account |

Mullvad and IVPN removed port forwarding, so no tool can open a port with them.

## Updates

The app checks the latest GitHub release shortly after launch and then once a day.

- **Install updates automatically** (Settings > Updates, on by default): new versions are downloaded, installed and the app restarts by itself.
- Turned off: use **Check for Updates…** in the menu, or **Check Now** in the settings, then **Install and Restart**.

Updates are downloaded over HTTPS from this repository's releases and checked against the SHA-256 checksum published with each release. Since the app is not notarized, they are not signed by Apple; build from source if you prefer to review every version. The app must be in a folder you can write to, such as Applications.

## How it works

Every cycle, the app:

1. finds the interface macOS uses to reach the VPN gateway (or the internet) and checks it is a tunnel (`utun`, `ipsec`, `wg`…);
2. asks the gateway for a mapping with NAT-PMP (RFC 6886), which also keeps it alive, or uses your fixed port;
3. reads qBittorrent's settings through its Web UI API and updates the listening port and network interface only if they differ.

## Build from source

```bash
git clone https://github.com/thymidin/vpnportsync
cd vpnportsync
bash scripts/bundle.sh        # needs Xcode command line tools
open build/VPNPortSync.app
```

Every push is built by GitHub Actions. Every `v*` tag publishes a release whose notes come from [CHANGELOG.md](CHANGELOG.md).

## Roadmap

- Private Internet Access port forwarding API

## License

MIT, see [LICENSE](LICENSE). Not affiliated with qBittorrent, Proton or Apple.
