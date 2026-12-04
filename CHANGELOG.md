# Changelog / 更新日志

## v1.4.0 (2026-12-04)

### English
- **Apple macOS HIG SwiftUI Visual Redesign (`AppleDesignSystem.swift`)**:
  - Built a native semantic design system using `NSVisualEffectView` (`.sidebar` & `.hudWindow` materials), macOS semantic colors, dynamic type hierarchy, and zero third-party libraries (fully compatible with macOS 11+ Light & Dark modes).
  - Upgraded the main window to a modern unified transparent titlebar with a translucent sidebar split into 5 workspaces (**Overview & Access**, **Folder & Protocols**, **Security & Limits**, **Active Clients**, and **Activity Logs** with Warnings/Errors filtering) and macOS System Settings–style grouped inset forms.
  - Redesigned the 60-second throughput chart in Apple Activity Monitor style (3 reference grid lines, Y-axis peak/mid scale, rounded strokes) and the menu bar popover in macOS Control Center card style, plus frosted-glass HUD toasts.

### 简体中文
- **Apple macOS HIG 原生 SwiftUI 视觉全面重构（`AppleDesignSystem.swift`）**：
  - 打造零依赖原生语义设计系统，基于 `NSVisualEffectView`（`.sidebar` / `.hudWindow` 毛玻璃材质）、macOS 系统语义色与动态字阶，完美适配 macOS 11+ 浅色/深色模式与任意强调色。
  - 主窗口升级为一体化透明标题栏 + 半透明毛玻璃侧边栏，清晰划分为 5 个工作区（**概览与接入**、**目录与协议**、**安全与限速**、**活跃连接**、**运行日志**支持按级别筛选），内容区采用系统设置风格圆角分组表单。
  - 重绘 Apple 活动监视器风格 60 秒实时速率趋势图（三档刻度网格、Y 轴峰值/中值刻度、圆角笔触）与 macOS 控制中心风格菜单栏弹窗，轻提示升级为毛玻璃胶囊 HUD。

---

## v1.3.0 (2026-12-04)

### English
- **Zero-Dependency Native Localization Engine (`L10n`)**: Added a thread-safe pure Swift localization engine supporting **Follow System / English / 简体中文** with persistent preference storage, covering the main dashboard, menu bar popover, 60-second speed chart, QR code sheet, permission labels, active clients, live logs, error messages, administrator prompts, and confirmation alerts.
- **Instant Live Language Switching (No Restart Required)**: Added a compact language switcher menu in the dashboard toolbar and a native **Language / 语言** submenu in the macOS app menu bar. Switching languages updates the entire UI and native menus immediately without interrupting active FTP / SFTP transfers.
- **Native macOS `.lproj` Resources & Layout Polish**: Bundled `en.lproj` and `zh-Hans.lproj` `InfoPlist.strings` with `CFBundleLocalizations` so system permission dialogs and file pickers localize natively; refined layout widths to avoid English text truncation.
- **Bilingual Documentation**: Upgraded repository docs to bilingual `README.md` (English) and `README_CN.md` (Simplified Chinese) with cross-links.

### 简体中文
- **零依赖原生多语言引擎 (`L10n`)**：新增线程安全纯 Swift 多语言核心模块，支持「跟随系统 / 简体中文 / English」三种模式并自动持久化，全面覆盖主窗口、菜单栏弹窗、60 秒速率图、二维码面板、权限标签、活跃连接、运行日志、错误详情、管理员授权提示与退出确认弹窗。
- **应用内实时热切换（无需重启）**：主窗口顶部工具栏新增语言快捷菜单，同时在 macOS 顶部应用菜单栏新增「语言 / Language」子菜单；切换后全界面与原生菜单立即刷新生效，不中断运行中的 FTP / SFTP 服务。
- **原生系统本地化资源与排版优化**：新增 `zh-Hans.lproj` 与 `en.lproj` 的 `InfoPlist.strings` 及 `CFBundleLocalizations` 声明，使局域网权限弹窗与系统文件选择器原生适配多语言；同步优化中/英文布局宽度防截断。
- **双语项目文档**：升级为英文主文档 `README.md` 与完整中文文档 `README_CN.md` 互相跳转。

---

## v1.2.0 (2026-12-04)

### English
- **Stability & Security Hardening (P0)**:
  - Switched FTP/SFTP file I/O to Swift throwing `FileHandle` APIs to prevent crashes on full disks or ejected external drives.
  - Eliminated cross-thread socket FD double-close races and made bandwidth throttling immediately cancellable.
  - Hardened `FileSystemJail` with per-component `lstat` checks against dangling symlinks and NUL paths, and enforced POSIX `unlink`/`rmdir` to prevent accidental deletion of non-empty directories.
  - Hardened `PortBinder` handoff with `0700` private dir, `0600` Unix socket, `getpeereid` root verification, 125s watchdog timeout, and 5s helper socket timeouts.
  - Added segmented `poll` backoff, 64-client connection limits (`421` on overflow), lifecycle generation tokens, and `flock` single-instance lock.
- **Protocol & UX Refinements (P1)**:
  - Added SFTP 8 MB receive buffer cap, 64 open-handle cap, `SSH_FXF_APPEND`, strict SSH padding/block alignment checks, FTP `PORT` anti-bounce SSRF validation + 10s non-blocking timeout, and 6-attempt auth throttling.
  - Added macOS sleep/wake handling, bound single-interface offline warnings, idle-zero metrics timer, non-focus-stealing menu bar popover, RFC URL percent-encoding, and unified quit confirmation via `applicationShouldTerminate`.
- **Performance & Security Polish (P2)**:
  - Cached thread-local `DateFormatter`, singleton `CIContext` + `NSCache` for QR codes, atomic `0600` SSH host key creation, and constant-time credential comparison.

### 简体中文
- **安全性与系统稳定性加固（P0）**：
  - FTP/SFTP 全面切换至 Swift `throws` 版 `FileHandle` API，防止磁盘写满或外接硬盘意外拔出引发未捕获异常闪退。
  - 拆分跨线程 `shutdown` 唤醒与单线程 `close` 所有权，杜绝 FD 双重关闭；令牌桶限速支持即时取消打断。
  - `FileSystemJail` 逐级 `lstat` 拦截悬空软链接越权与含 NUL 路径；删除操作严格改用 `unlink`/`rmdir` 防止误删非空目录树。
  - `PortBinder` 移交通道加固为 `0o700` 私有目录 + `0o600` Socket + `getpeereid` root 校验，新增 125 秒看门狗与助手 5 秒收发超时。
  - 监听循环改用分段 `poll` 退避、默认 64 路并发上限、启停代际令牌与 `flock` 单实例锁。
- **协议边界与无干扰体验优化（P1）**：
  - SFTP 增加 8 MB 接收缓冲上限、64 句柄上限、`SSH_FXF_APPEND` 追加写与块对齐校验；FTP `PORT` 强制同 IP 防 Bounce SSRF + 10 秒超时；双协议加入连续 6 次认证失败限流断开。
  - 监听系统休眠唤醒自动刷新网卡与 Bonjour、单网卡离线告警、停服零空转定时器、菜单栏不抢焦点、标准 URL 编码及 `applicationShouldTerminate` 统一退出确认。
- **性能与细节打磨（P2）**：
  - 线程局部 `DateFormatter` 缓存、`CIContext` 单例与二维码 `NSCache` 缓存、SSH 主机私钥 `0600` 原子创建与恒定时间账密比对。

---

## v1.1.0 (2026-12-01)

### English
- **Pure Native Dual-Protocol Engine**: Native Swift FTP (`PASV`/`EPSV`, UTF-8, `REST`, `LIST`/`MLSD`, anonymous/password) and SSHv2 + SFTP v3 (`curve25519-sha256`, `ssh-ed25519`, `aes256/128-gcm`, `aes256/128-ctr` + `hmac-sha2-256/512`).
- **SFTP Anonymous / No-Password Login**: RFC 4252 `"none"` auth support with write-permission safety warnings.
- **Transient Privileged Port Binding (`21` / `22`)**: Lightweight `PortBinder` hands off bound sockets via `SCM_RIGHTS` so the server always runs unprivileged.
- **Directory Jail, Multi-NIC Access & Monitoring**: Three permission modes, directory presets, multi-NIC URL/CLI copy, native QR codes, Bonjour broadcast, 60s speed chart, active client management, live bandwidth limits, auto sleep prevention, and GitHub Actions Universal Binary release workflow.

### 简体中文
- **双协议纯 Swift 引擎**：原生实现 FTP（多网卡自适应 `PASV`/`EPSV`、UTF-8、`REST`、`LIST`/`MLSD`、匿名/账密）与 SSHv2 + SFTP v3（`curve25519-sha256`、`ssh-ed25519`、`aes256/128-gcm`、`aes256/128-ctr` + `hmac-sha2-256/512`）。
- **SFTP 匿名/免密登录**：支持 RFC 4252 `"none"` 认证（及空密码 GUI 客户端），可写模式下自动安全提醒。
- **瞬时提权特权端口监听（`21` / `22`）**：独立 `PortBinder` 通过 `SCM_RIGHTS` 移交监听 Socket，文件服务端全程以普通用户运行。
- **目录隔离、多网卡接入与监控**：三档权限、常用预设、多网卡接入地址与命令复制、原生二维码、Bonjour 广播、60 秒速率趋势图、活跃连接踢出、运行中实时限速、自动防休眠及 GitHub Actions 通用版发布工作流。
