# Changelog

All notable changes to VPN Port Sync. Each release's notes on GitHub are taken from this file.

## [0.5.1] - 2026-12-21

### Fixed
- Build fix: 0.5.0 was tagged before a compile error was fixed and has no download. 0.5.1 is the first available build with all of 0.5.0's changes below (no Web UI needed, ReTransmission, three update modes).

## [0.5.0] - 2026-12-21

### Added
- Works without the Web UI (new default): the port is written into the client's own settings while it is closed. If the VPN gives a new port while the client is open, the app quits it cleanly, writes the new port and reopens it in the background (Settings > Torrent client > Restart … when the port changes).
- For qBittorrent, the "confirm on exit" dialog is turned off in its settings so that the restart is never blocked.
- ReTransmission support, alongside qBittorrent and Transmission.
- Three update modes: install automatically, notify me only (one notification per new version), or manual (no automatic check).

### Changed
- The Web UI / remote access becomes an option ("Connection" setting), for live changes without restarting the client.
- The former "Install updates automatically" switch is migrated: on becomes "Install automatically", off becomes "Notify me only".

## [0.4.0] - 2026-12-21

### Added
- qBittorrent starts with the right port: while it is closed, the app writes the VPN's port and interface into its settings file (`~/.config/qBittorrent/qBittorrent.ini`), so there is no window with the old port at launch.
- Sync a few seconds after qBittorrent or Transmission is opened, instead of waiting for the next cycle.

## [0.3.2] - 2026-12-20

### Fixed
- The automatic update check now runs at launch. Until now it only started once the menu had been opened.

### Added
- A notification confirms the new version after an update.

## [0.3.1] - 2026-12-20

### Added
- Instant resync after a network change (VPN reconnect, wake from sleep, new Wi-Fi): the new forwarded port reaches the torrent client within about 3 seconds instead of up to 45.
- "Copy VPN Port" in the menu, handy for checking the port on a port-testing website.

## [0.3.0] - 2026-12-20

### Added
- Built-in updates: the app checks GitHub releases shortly after launch and then daily, and can install them by itself (Settings > Updates > Install updates automatically, on by default).
- "Check for Updates…" in the menu and "Check Now" in the settings, with an Install and Restart dialog.
- Each update is downloaded over HTTPS and verified against a SHA-256 checksum published with the release before the app is replaced and relaunched.

## [0.2.2] - 2026-12-20

### Fixed
- NAT-PMP requests lost on the network no longer show an error: each request is retried (1, 2 then 4 s), and an error is reported only after three failed cycles in a row. The forwarded port stays in place in the meantime.
- The "P2P server" hint is now translated and only shown when the failures persist.
- First-launch instructions updated for macOS Sequoia and later (System Settings > Privacy & Security > Open Anyway).

## [0.2.1] - 2026-12-20

### Changed
- The menu bar shield is monochrome again and follows the menu bar's appearance; the status is shown by the symbol (check, exclamation mark, cross).

## [0.2.0] - 2026-12-20

### Added
- Transmission support through its remote access (RPC): the listening port is kept in sync with the VPN.
- "Torrent client" setting to choose between qBittorrent and Transmission, with separate addresses and credentials.

## [0.1.1] - 2026-12-20

### Added
- App icon.
- French translation (menu, settings, status, errors, notifications).

### Changed
- Colored menu bar shield (green, orange, red) depending on the status.

## [0.1.0] - 2026-12-20

### Added
- First release: menu bar app keeping qBittorrent's listening port in sync with the VPN's forwarded port.
- Proton VPN and any NAT-PMP gateway (built-in NAT-PMP client), or a fixed port (AirVPN, Windscribe…).
- Automatic binding of qBittorrent to the VPN interface.
- Notifications, open at login, log file.
- Universal app (Intel and Apple Silicon), macOS 13 or later.
