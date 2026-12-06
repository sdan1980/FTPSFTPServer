# FTP & SFTP Server for macOS

**English** | [简体中文](README_CN.md)

> A **100% pure native Swift, zero-dependency, Python-free** macOS LAN FTP & SFTP file server utility built for both modern Apple Silicon Macs and older Intel Macs (macOS 11+), ready out of the box.

![Platform](https://img.shields.io/badge/platform-macOS%2011%2B-blue)
![Language](https://img.shields.io/badge/language-Swift-orange)
![Dependencies](https://img.shields.io/badge/dependencies-0-brightgreen)
![Localization](https://img.shields.io/badge/i18n-English%20%7C%20%E7%AE%80%E4%BD%93%E4%B8%AD%E6%96%87-blueviolet)
![License](https://img.shields.io/badge/license-MIT-lightgrey)

---

## Key Features

### 1. Pure Native Dual-Protocol Engine (Zero Third-Party Libraries)
- **FTP Server**: Pure Swift POSIX socket engine supporting multi-NIC adaptive passive mode (`PASV` / `EPSV`), UTF-8 filenames, resumable transfers (`REST`), `LIST` / `MLSD`, anonymous or username/password authentication, default port `21` (customizable).
- **SFTP Server**: Full **SSHv2 + SFTP v3** implementation powered strictly by Apple's `CryptoKit` and `CommonCrypto`:
  - Key exchange: `curve25519-sha256`, `curve25519-sha256@libssh.org`
  - Host & client keys: `ssh-ed25519` (host private key is atomically created with `0600` permissions under `~/Library/Application Support/FTPSFTPServer/` so clients won't see host key mismatch warnings across restarts)
  - Ciphers & MACs: `aes256-gcm@openssh.com`, `aes128-gcm@openssh.com`, `aes256-ctr`, `aes128-ctr` + `hmac-sha2-256` / `hmac-sha2-512`
  - Authentication: Password, Ed25519 SSH public key, and optional **SFTP anonymous / no-password login (RFC 4252 `none`)**, default port `22` (customizable).

### 2. Safe Privileged Port Binding (`21` / `22`)
- When listening on ports `< 1024`, the lightweight `PortBinder` helper requests a one-time native macOS administrator authorization, binds the socket, transfers the listening file descriptor via Unix Domain Socket (`SCM_RIGHTS`) inside a `0700` private channel with `getpeereid` root verification, and **exits immediately**.
- **The file server itself always runs as your standard user**, preserving normal file ownership and leaving zero background daemons or firewall rules behind.
- Switching to ports `>= 1024` (e.g. `2121` / `2222`) launches directly with zero elevation prompts.

### 3. Directory Jail, Fine-Grained Permissions & Presets
- Defaults to `~/Downloads`, with a native folder picker for any local or external drive (`/Volumes/...`).
- Save and switch between **Favorite Directory Presets** (folder + permission pairs) in one click.
- Three permission modes: **Read-Only** / **Upload-Only (no overwrite or delete)** / **Read & Write**.
- Strict path isolation with per-component `lstat` checks to block `../` traversal, symlink escapes, dangling symlink writes, and accidental non-empty directory removal.

### 4. Multi-NIC Discovery & Effortless Client Connection
- Real-time enumeration and monitoring of all active network interfaces (Ethernet / Wi-Fi / Bridge / Virtual / VPN). Listens on all interfaces (`0.0.0.0`) by default and lists every reachable URL, or bind to a single interface with offline alerts.
- One-click copy for URLs / `sftp` CLI commands, native QR code generation (for phones & tablets), and Bonjour (mDNS) LAN discovery.

### 5. Apple HIG Native UI, Menu Bar Control Center & Multilingual Support
- **Modern macOS Native Visuals**: Unified transparent titlebar, translucent `.sidebar` navigation, macOS System Settings–style grouped inset forms, Activity Monitor–style **60-second throughput chart**, Control Center–style menu bar popover, and frosted-glass HUD toasts — seamlessly adapting to Light and Dark modes.
- **Bilingual Native UI (English & 简体中文)**: Automatically follows your macOS system language and supports **instant live switching** from the sidebar or app menu without restarting.
- Persistent menu bar status item with live transfer speed; closing the dashboard keeps the server running silently in the background. Active transfers trigger a safety confirmation before stopping or quitting.
- Real-time client count, download/upload speeds, cumulative traffic, active client list with per-client disconnect, live bandwidth limiter (token bucket), auto sleep prevention (`IOPMAssertion`), and filterable live logs.

---

## Installation & Usage

### Direct Download (Recommended)
Download the latest Universal `.dmg` or `.zip` from **[Releases](../../releases)** and drag `FTPSFTPServer.app` into `/Applications`.

> On first launch, if macOS Gatekeeper warns about an unverified developer, click **Open Anyway** in **System Settings → Privacy & Security**, or run:
> ```bash
> xattr -cr /Applications/FTPSFTPServer.app
> ```

### Build from Source

Requires only macOS Command Line Tools (Swift 5.3+, **full Xcode is not required**):

```bash
git clone https://github.com/sdan1980/FTPSFTPServer.git
cd FTPSFTPServer

# Build dist/FTPSFTPServer.app (auto-generates native AppIcon.icns)
chmod +x scripts/build-app.sh scripts/build-dmg.sh
./scripts/build-app.sh

# Package a distributable .dmg installer
./scripts/build-dmg.sh
```

> Pushing a `v*` tag (e.g. `git tag v1.4.1 && git push --tags`) triggers [.github/workflows/release.yml](.github/workflows/release.yml) to run the full self-test suite, compile a **Universal Binary (Apple Silicon + Intel)**, and publish `.dmg` and `.zip` artifacts to GitHub Releases.

---

## FAQ

- **Port `22` is already in use**: Check **System Settings → General → Sharing → Remote Login**. Either disable Remote Login or change the SFTP port in the app to `2222`.
- **How do I connect with SFTP no-password login enabled?** Simply run `sftp <Mac-LAN-IP>` (e.g. `sftp 192.168.0.51` or `sftp -P 2222 192.168.0.51`) in Terminal. Pairing no-password mode with **Read-Only** permission is strongly recommended.

---

## License

Released under the [MIT License](LICENSE).
