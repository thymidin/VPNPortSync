# VPN Port Sync

A small macOS menu bar app that keeps the **listening port of qBittorrent, Transmission or ReTransmission** in sync with the port your **VPN forwards** to you, and binds qBittorrent to the VPN interface so nothing leaks if the VPN drops.

Many VPNs (Proton VPN among them) give you a new forwarded port every time you reconnect. Without updating qBittorrent, incoming connections fail and you seed poorly. VPN Port Sync does it for you, every 45 seconds.

## Features

- Lives in the menu bar: status at a glance, current VPN port, client port and interface
- **Proton VPN** out of the box (NAT-PMP on `10.2.0.1`)
- **Private Internet Access**, through its own app (no account details needed)
- **Any NAT-PMP VPN** with a custom gateway
- **Fixed-port VPNs** (AirVPN, Windscribe…): enter the port once
- Works with **qBittorrent**, **Transmission** and **ReTransmission**, **without any Web UI** (optional Web UI / remote access for live changes)
- Prepares qBittorrent while it is closed, so it starts with the right port and interface
- Binds qBittorrent to the VPN interface (`utunX`) automatically, or to a name you choose
- Checks that the client really holds the port open on your Mac
- **Test from the Internet**: one click to know whether other people can reach you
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

## Set up your torrent client

**Nothing to enable by default.** VPN Port Sync writes the port straight into the client's settings while it is closed (qBittorrent: `~/.config/qBittorrent/qBittorrent.ini`; Transmission and ReTransmission: their macOS preferences). If the VPN hands out a new port while the client is open, it has to restart to use it. Choose what happens in the settings:

- **Restart it automatically** (default): the app quits the client cleanly, writes the new port and reopens it in the background. Transfers pause for a few seconds.
- **Ask me first**: a notification with *Now* and *Later*. You can also restart it from the menu.
- **Never restart it**: the app only tells you.

For qBittorrent, the app also binds it to the VPN interface and turns off **Use UPnP / NAT-PMP port forwarding from my router** (with a VPN, the port to open is the VPN's). Unless you chose *Never restart it*, it also turns off qBittorrent's "confirm on exit" dialog. These changes are made while qBittorrent is closed, so the very first restart may still ask you to confirm. Transmission's own quit confirmation is only suspended during the restart.

### Optional: live changes without restarting

Choose **Connection: Web UI / remote access** in the settings, then:

- **qBittorrent**: Preferences > Web UI, enable it on `127.0.0.1:8080` and tick **Bypass authentication for clients on localhost** (or enter the username and password in VPN Port Sync).
- **Transmission / ReTransmission**: Settings > Remote, tick **Enable remote access** (port `9091`). Only the port is synchronized; they can't be bound to an interface remotely.

## Set up your VPN

| VPN | In VPN Port Sync | On the VPN side |
|---|---|---|
| Proton VPN | Provider: *Proton VPN* | Connect to a P2P server and turn **Port forwarding** on (paid plans) |
| Private Internet Access | Provider: *Private Internet Access* | Turn **port forwarding** on in its app, choose a region that supports it, reconnect |
| Other NAT-PMP VPN | Provider: *Other VPN with NAT-PMP*, enter its gateway | Enable port forwarding |
| AirVPN, Windscribe… | Provider: *Fixed port*, enter the port | Create the forwarded port in your account |

Mullvad and IVPN removed port forwarding, so no tool can open a port with them.

## Updates

The app checks the latest GitHub release shortly after launch and then once a day.

Choose what happens in **Settings > Updates**:

- **Install automatically** (default): new versions are downloaded and installed, and the app restarts by itself.
- **Notify me only**: one notification per new version; install it from the menu.
- **Manual**: no automatic check at all; use **Check for Updates…** in the menu when you want.

Updates are downloaded over HTTPS from this repository's releases and checked against the SHA-256 checksum published with each release. Since the app is not notarized, they are not signed by Apple; build from source if you prefer to review every version. The app must be in a folder you can write to, such as Applications.

## How it works

Every cycle, the app:

1. finds the interface macOS uses to reach the VPN gateway (or the internet) and checks it is a tunnel (`utun`, `ipsec`, `wg`…);
2. gets the forwarded port: a NAT-PMP mapping (RFC 6886), which also keeps it alive, the Private Internet Access app's `piactl` tool, or your fixed port;
3. compares it with the client's settings and updates them only if they differ, as described above;
4. checks with `lsof` that the client holds the port open on this Mac. This is a local check: it does not prove that the port is reachable from the internet.

To know that, choose **Test from the Internet** in the menu while your client is open. The app asks [ifconfig.co](https://ifconfig.co) (free and [open source](https://github.com/mpolden/echoip)) to connect to your port. The service sees your VPN's address and the port, nothing else. The test only runs when you click, and only through the VPN.

## Report a problem

Choose **Copy Diagnostics** in the menu and paste the result in an issue. It holds your settings, the ports and the last lines of the log, without passwords or IP addresses.

## Build from source

```bash
git clone https://github.com/thymidin/vpnportsync
cd vpnportsync
swift test                    # optional, needs Xcode
bash scripts/bundle.sh        # needs Xcode 26 or later
open build/VPNPortSync.app
```

Every push to `main` is tested and built by GitHub Actions. To release, add a version to [CHANGELOG.md](CHANGELOG.md), then run the **Publish** workflow from the Actions tab: it releases that same build, with the changelog as notes.

## License

MIT, see [LICENSE](LICENSE). Not affiliated with qBittorrent, Transmission, Proton, Private Internet Access or Apple.
