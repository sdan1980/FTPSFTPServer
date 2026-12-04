# FTP & SFTP Server for macOS

[English](README.md) | **简体中文**

> 一款 **100% 纯苹果原生 Swift、零第三方依赖、无需 Python** 的 macOS 局域网 FTP & SFTP 文件服务端工具，兼顾现代 Apple Silicon Mac 与老旧 Intel Mac（macOS 11+），开箱即用。

![Platform](https://img.shields.io/badge/platform-macOS%2011%2B-blue)
![Language](https://img.shields.io/badge/language-Swift-orange)
![Dependencies](https://img.shields.io/badge/dependencies-0-brightgreen)
![Localization](https://img.shields.io/badge/i18n-English%20%7C%20%E7%AE%80%E4%BD%93%E4%B8%AD%E6%96%87-blueviolet)
![License](https://img.shields.io/badge/license-MIT-lightgrey)

---

## 核心特性

### 1. 纯原生双协议引擎（零第三方库）
- **FTP 服务端**：纯 Swift POSIX Socket 实现，支持多网卡自适应被动模式（`PASV` / `EPSV`）、UTF-8 文件名、断点续传（`REST`）、`LIST` / `MLSD`、匿名登录或账号密码登录，默认端口 `21`（可自定义）。
- **SFTP 服务端**：基于苹果原生 `CryptoKit` 与 `CommonCrypto` 实现完整的 **SSHv2 + SFTP v3** 协议栈：
  - 密钥交换：`curve25519-sha256`、`curve25519-sha256@libssh.org`
  - 主机与客户端公钥：`ssh-ed25519`（主机私钥以 `0600` 权限原子持久化至 `~/Library/Application Support/FTPSFTPServer/`，重启不触发指纹变更警告）
  - 加密与校验：`aes256-gcm@openssh.com`、`aes128-gcm@openssh.com`、`aes256-ctr`、`aes128-ctr` + `hmac-sha2-256` / `hmac-sha2-512`
  - 认证方式：账号密码、Ed25519 SSH 公钥、以及可选的 **SFTP 匿名/免密登录（RFC 4252 `none` 认证）**，默认端口 `22`（可自定义）。

### 2. 安全的特权端口监听（`21` / `22`）
- 监听 `< 1024` 端口时，通过内置极轻量 `PortBinder` 助手弹出一次原生 macOS 管理员授权框，完成端口绑定后在 `0700` 私有通道内经 `getpeereid` 校验 root 身份并通过 Unix Domain Socket（`SCM_RIGHTS`）移交监听 Socket 后**立即退出**。
- **文件服务端全程以普通用户权限运行**，上传文件属主正常，应用停止或异常退出时内核自动释放端口，不残留任何后台守护进程或防火墙规则。
- 若将端口修改为 `>= 1024`（如 `2121` / `2222`），则全程免弹窗直接启动。

### 3. 目录隔离、权限控制与常用预设
- 默认共享 `~/Downloads`，通过原生弹窗自由切换任意文件夹（支持外接硬盘 `/Volumes/...`）。
- 支持保存与一键切换 **常用目录预设**（目录 + 权限组合）。
- 三档精细权限：**只读（仅下载）** / **仅上传（不可覆盖与删除）** / **完全读写**。
- 严格路径沙盒校验（逐级 `lstat` 核查），拦截 `../` 目录穿越、软链接逃逸、悬空软链接越权写入及非空目录误删。

### 4. 多网卡支持与便捷接入
- 实时枚举并热监听本机全部活跃网卡（以太网 / Wi-Fi / 桥接 / 虚拟网卡 / VPN），默认监听全部网卡（`0.0.0.0`）并完整列出每张网卡的接入地址，也可指定绑定单张内网网卡（断线自动告警）。
- 一键复制连接地址 / `sftp` 终端命令、原生二维码生成（手机/平板扫码直连）、Bonjour（mDNS）局域网广播发现。

### 5. Apple HIG 原生视觉、控制中心菜单栏 & 多语言
- **现代 macOS 原生视觉体系**：一体化透明标题栏 + 半透明毛玻璃侧边栏、系统设置风格圆角分组表单、活动监视器风格 **60 秒实时速率趋势图**、控制中心风格菜单栏弹窗与毛玻璃悬浮轻提示，无缝适配浅色与深色模式。
- **中/英双语原生支持**：默认自动跟随 macOS 系统语言，并支持在侧边栏底部与顶部应用菜单栏中**一键实时热切换（简体中文 / English / 跟随系统），无需重启应用**。
- 顶部菜单栏常驻状态与实时网速显示，关闭主窗口后自动在后台继续运行，点击「退出」或「停止」在存在活跃传输时会弹出二次确认防误触。
- 实时展示连接数、客户端下载/上传速率、累计流量、活跃连接明细（含来源 IP、当前传输文件、支持单个断开）、支持级别筛选的实时日志、运行中实时限速与 **自动防休眠（`IOPMAssertion`）**。

---

## 安装与使用

### 直接下载（推荐）
前往本仓库右侧的 **[Releases](../../releases)** 页面下载最新的通用版 `.dmg` 安装镜像或 `.zip` 压缩包，将 `FTPSFTPServer.app` 拖入 `/Applications` 即可使用。

> 首次打开若遇到 macOS Gatekeeper 提示「无法验证开发者」，可在「系统设置 -> 隐私与安全性」点击「仍要打开」，或在终端执行：
> ```bash
> xattr -cr /Applications/FTPSFTPServer.app
> ```

### 本地从源码编译打包

仅需安装 macOS Command Line Tools（Swift 5.3+，**无需安装完整 Xcode**）：

```bash
git clone https://github.com/sdan1980/FTPSFTPServer.git
cd FTPSFTPServer

# 编译并打包 dist/FTPSFTPServer.app（自动生成原生 AppIcon.icns 与多语言资源）
chmod +x scripts/build-app.sh scripts/build-dmg.sh
./scripts/build-app.sh

# 一键制作可分发的 .dmg 安装镜像
./scripts/build-dmg.sh
```

> 推送 `v*` 标签（如 `git tag v1.4.0 && git push --tags`）后，[.github/workflows/release.yml](.github/workflows/release.yml) 会自动运行全套端到端测试、在 macOS Runner 上编译 **Universal Binary（Apple Silicon + Intel）** 并上传 `.dmg` 与 `.zip` 到 GitHub Releases。

---

## 常见问题

- **提示端口 `22` 被占用**：请检查 macOS「系统设置 -> 通用 -> 共享 -> 远程登录」是否已开启；关闭系统远程登录，或将应用内 SFTP 端口改为 `2222` 即可。
- **开启 SFTP 免密登录后怎么连接？** 终端直接输入 `sftp <Mac局域网IP>`（如 `sftp 192.168.0.51` 或 `sftp -P 2222 192.168.0.51`）即可免用户名免密码直连；建议搭配「只读」权限使用。

---

## 开源协议

本项目基于 [MIT License](LICENSE) 开源。
