# Changelog

All notable changes to VPN Port Sync. Each release's notes on GitHub are taken from this file.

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
