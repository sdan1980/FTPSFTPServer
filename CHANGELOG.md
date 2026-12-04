# 更新日志 (Changelog)

## v1.2.0 (2026-12-04)

### 安全性与系统稳定性加固（P0）
- **文件 I/O 防崩溃**：FTP 与 SFTP 服务端全面切换至 Swift `throws` 版 `FileHandle` API（`read(upToCount:)` / `write(contentsOf:)`），避免磁盘写满或外接硬盘意外拔出时抛出未捕获 OC 异常导致闪退。
- **杜绝跨线程 FD 双重关闭**：拆分跨线程 `shutdown` 唤醒与单线程 `close` 所有权，踢人或停止服务时不再出现 FD 复用误关；令牌桶限速支持即时取消打断。
- **路径隔离与防误删增强**：`FileSystemJail` 改为逐级 `lstat` 校验，彻底拦截悬空软链接越权创建与含 NUL 畸形路径；FTP `DELE`/`RMD` 与 SFTP `REMOVE`/`RMDIR` 严格改用 `unlink`/`rmdir`，防止误删非空目录树。
- **特权端口助手加固**：`PortBinder` 移交通道改为 `0o700` 私有目录 + `0o600` Socket + `getpeereid` 校验 root 身份；新增 125 秒看门狗超时、取消终止与助手 5 秒收发超时，杜绝孤儿 root 进程与 FD 双关。
- **高负载与防卡死保护**：监听循环改用分段 `poll` + `errno` 分类退避防 100% CPU 空转；新增默认 64 路并发连接上限（超限 FTP 返回 `421`）并使用受限独立线程避免耗尽 GCD 线程池。
- **启停状态机与单实例锁**：`ServerCoordinator` 引入代际令牌消除快速启停/中途取消竞态；应用启动加入 `flock` 单实例锁防多开冲突。

### 协议边界与无干扰体验优化（P1）
- **防滥用与协议完善**：SFTP 限制单会话接收缓冲（8 MB）与打开句柄数（64）、支持 `SSH_FXF_APPEND` 追加写、校验 SSH 块对齐与 `padLen >= 4`；FTP `PORT` 强制校验对端 IP 防 Bounce (SSRF) 并采用 10 秒非阻塞超时；FTP/SFTP 均加入连续 6 次认证失败限流断开。
- **休眠唤醒与无干扰交互**：监听 `NSWorkspace.didWakeNotification` 自动刷新网卡并重发 Bonjour；检测已绑定单网卡离线并告警；指标定时器仅服务运行时启停（停服零空转）；菜单栏弹窗不再强抢其他窗口焦点。
- **URL 编码与统一退出拦截**：对含 `@ : / # %` 空格的账密做标准 Percent-Encoding，接入地址实时联动端口输入；通过 `applicationShouldTerminate` 统一接管所有退出入口（含 Dock 右键退出，关机时不阻塞）。

### 性能与细节打磨（P2）
- 线程局部复用 `DateFormatter` 加速大目录列表；`QRCodeImageView` 复用全局单例 `CIContext` 与 `NSCache` 缓存；SSH 主机私钥改用 `open(..., 0o600)` 原子创建并告警写入失败；账密校验采用恒定时间比较。

## v1.1.0 (2026-12-01)

### 新增功能
- **双协议纯 Swift 引擎**：原生实现 FTP（支持多网卡自适应 `PASV`/`EPSV`、UTF-8、`REST` 断点续传、`LIST`/`MLSD`、匿名/账密）与 SSHv2 + SFTP v3（`curve25519-sha256`、`ssh-ed25519`、`aes256-gcm@openssh.com`、`aes128-gcm@openssh.com`、`aes256-ctr`、`aes128-ctr` + `hmac-sha2-256/512`）。
- **SFTP 匿名/免密登录**：支持 RFC 4252 `"none"` 认证（及空密码 GUI 客户端），并在可写模式下自动弹出安全提醒。
- **瞬时提权特权端口监听（21 / 22）**：通过独立 `PortBinder` 与 `SCM_RIGHTS` 移交监听 Socket，文件服务端全程以普通用户权限运行，退出无残留。
- **目录越权隔离与常用预设**：默认 `~/Downloads`，拦截 `../` 穿越与软链接逃逸，支持只读 / 仅上传 / 完全读写三档权限及常用预设一键切换。
- **多网卡枚举与便捷接入**：实时列出所有活跃网卡（以太网/Wi-Fi/桥接/虚拟网卡/VPN）接入地址，支持绑定单网卡、一键复制、原生二维码与 Bonjour 广播。
- **主窗口 + 菜单栏实时监控**：内置 60 秒实时速率趋势图、活跃连接列表与单连接踢出、轻量日志、自动防休眠与活跃传输防误触退出确认。
- **运行中实时限速**：令牌桶算法统一控制 FTP/SFTP 下载与上传带宽。
- **开源发布基础设施**：原生 `AppIcon.icns` 图标生成、`.app` / `.dmg` 打包脚本、MIT 协议与 GitHub Actions Universal Binary 自动发布工作流。
