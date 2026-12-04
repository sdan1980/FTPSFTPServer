import SwiftUI
import AppKit
import ServerCore

struct QRPopoverTarget: Identifiable {
    let id = UUID()
    let title: String
    let displayURL: String
    let payload: String
}

public struct MainDashboardView: View {
    @ObservedObject var viewModel: AppViewModel

    @State private var selectedTab: Int = 0
    @State private var showPassword: Bool = false
    @State private var showPublicKeys: Bool = false
    @State private var qrTarget: QRPopoverTarget? = nil

    public init(viewModel: AppViewModel) {
        self.viewModel = viewModel
    }

    public var body: some View {
        let _ = viewModel.appLanguage
        return VStack(spacing: 0) {
            headerBar
            Divider()
            statusMetricsStrip
            Divider()
            contentTabs
        }
        .frame(minWidth: 860, minHeight: 620)
        .overlay(toastOverlay, alignment: .bottom)
        .sheet(item: $qrTarget) { target in
            qrSheet(target)
        }
    }

    // MARK: - 顶部控制栏

    private var headerBar: some View {
        HStack(spacing: 12) {
            HStack(spacing: 8) {
                Circle()
                    .fill(statusColor)
                    .frame(width: 11, height: 11)
                VStack(alignment: .leading, spacing: 2) {
                    Text("FTP & SFTP Server")
                        .font(.system(size: 16, weight: .semibold))
                    Text(viewModel.status.displayText)
                        .font(.system(size: 11))
                        .foregroundColor(statusSubtitleColor)
                        .lineLimit(2)
                }
            }

            Spacer()

            if viewModel.status == .starting {
                ProgressView()
                    .scaleEffect(0.7)
                    .frame(width: 20, height: 20)
            }

            Menu {
                ForEach(AppLanguage.allCases) { lang in
                    Button(action: {
                        viewModel.setLanguage(lang)
                    }) {
                        Text(viewModel.appLanguage == lang ? "✓ \(lang.menuDisplayName)" : lang.menuDisplayName)
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "globe")
                    Text(viewModel.appLanguage.shortBadge)
                        .font(.system(size: 12))
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color(NSColor.controlBackgroundColor))
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(Color.secondary.opacity(0.35), lineWidth: 1)
                )
                .cornerRadius(6)
            }
            .menuStyle(BorderlessButtonMenuStyle())
            .fixedSize()
            .help(L10n.t("切换界面语言", "Switch language"))

            Button(action: {
                viewModel.toggleServer()
            }) {
                HStack(spacing: 5) {
                    Image(systemName: viewModel.status.isRunning ? "stop.fill" : "play.fill")
                    Text(viewModel.status.isRunning ? L10n.t("停止服务器", "Stop Server") : L10n.t("启动服务器", "Start Server"))
                        .fontWeight(.medium)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .background(viewModel.status.isRunning ? Color.orange : Color.accentColor)
                .foregroundColor(.white)
                .cornerRadius(6)
            }
            .buttonStyle(PlainButtonStyle())
            .disabled(viewModel.status == .starting)

            Button(action: {
                viewModel.requestQuitApp()
            }) {
                HStack(spacing: 4) {
                    Image(systemName: "power")
                    Text(L10n.t("退出", "Quit"))
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Color(NSColor.controlBackgroundColor))
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(Color.secondary.opacity(0.35), lineWidth: 1)
                )
                .cornerRadius(6)
            }
            .buttonStyle(PlainButtonStyle())
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .background(Color(NSColor.windowBackgroundColor))
    }

    private var statusColor: Color {
        switch viewModel.status {
        case .running: return .green
        case .starting: return .orange
        case .stopped: return .gray
        case .error: return .red
        }
    }

    private var statusSubtitleColor: Color {
        if case .error = viewModel.status { return .red }
        return .secondary
    }

    // MARK: - 实时指标条

    private var statusMetricsStrip: some View {
        VStack(spacing: 8) {
            HStack(spacing: 12) {
                metricCard(
                    icon: "person.2.fill",
                    iconColor: .blue,
                    title: L10n.t("当前连接", "Active Clients"),
                    value: "\(viewModel.snapshot.activeConnections.count)",
                    subValue: viewModel.status.isRunning ? L10n.t("监听中", "Listening") : L10n.t("未启动", "Stopped")
                )
                metricCard(
                    icon: "arrow.up.circle.fill",
                    iconColor: .green,
                    title: L10n.t("设备下载速率", "Download Speed"),
                    value: ByteFormatting.formatSpeed(viewModel.snapshot.downloadSpeedBps),
                    subValue: L10n.t("累计 \(ByteFormatting.formatBytes(viewModel.snapshot.totalDownloadedBytes))", "Total \(ByteFormatting.formatBytes(viewModel.snapshot.totalDownloadedBytes))")
                )
                metricCard(
                    icon: "arrow.down.circle.fill",
                    iconColor: .purple,
                    title: L10n.t("设备上传速率", "Upload Speed"),
                    value: ByteFormatting.formatSpeed(viewModel.snapshot.uploadSpeedBps),
                    subValue: L10n.t("累计 \(ByteFormatting.formatBytes(viewModel.snapshot.totalUploadedBytes))", "Total \(ByteFormatting.formatBytes(viewModel.snapshot.totalUploadedBytes))")
                )
                metricCard(
                    icon: "folder.fill",
                    iconColor: .orange,
                    title: L10n.t("权限模式", "Permission"),
                    value: viewModel.config.permission.shortName,
                    subValue: viewModel.config.preventSleep ? L10n.t("已启用防休眠", "Sleep prevented") : L10n.t("允许系统休眠", "Sleep allowed")
                )
            }

            if viewModel.status.isRunning {
                SpeedChartView(
                    downloadSamples: viewModel.downloadHistory,
                    uploadSamples: viewModel.uploadHistory,
                    language: L10n.effectiveLanguage
                )
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        .background(Color(NSColor.controlBackgroundColor).opacity(0.5))
    }

    private func metricCard(icon: String, iconColor: Color, title: String, value: String, subValue: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 18))
                .foregroundColor(iconColor)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 10))
                    .foregroundColor(.secondary)
                Text(value)
                    .font(.system(size: 14, weight: .semibold, design: .monospaced))
                    .lineLimit(1)
                Text(subValue)
                    .font(.system(size: 10))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(10)
        .background(Color(NSColor.controlBackgroundColor))
        .cornerRadius(8)
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(Color.secondary.opacity(0.15), lineWidth: 1)
        )
    }

    // MARK: - 主体标签页

    private var contentTabs: some View {
        VStack(spacing: 0) {
            Picker("", selection: $selectedTab) {
                Text(L10n.t("服务配置与接入", "Configuration & Access")).tag(0)
                Text(L10n.t("活跃连接 (\(viewModel.snapshot.activeConnections.count))", "Active Clients (\(viewModel.snapshot.activeConnections.count))")).tag(1)
                Text(L10n.t("运行日志 (\(viewModel.logs.count))", "Logs (\(viewModel.logs.count))")).tag(2)
            }
            .pickerStyle(SegmentedPickerStyle())
            .padding(.horizontal, 18)
            .padding(.vertical, 10)

            Divider()

            Group {
                if selectedTab == 0 {
                    configAndAccessTab
                } else if selectedTab == 1 {
                    activeConnectionsTab
                } else {
                    logsTab
                }
            }
        }
    }

    // MARK: - Tab 1: 服务配置与多网卡接入

    private var configAndAccessTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                // 1. 共享目录与权限
                sectionBox(title: L10n.t("共享目录与读写权限", "Shared Folder & Permissions"), icon: "folder.badge.gearshape") {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 8) {
                            TextField(L10n.t("共享目录路径", "Shared folder path"), text: $viewModel.config.rootDirectory)
                                .textFieldStyle(RoundedBorderTextFieldStyle())
                                .disabled(viewModel.isEditingLocked)

                            Button(L10n.t("选择目录…", "Browse…")) {
                                viewModel.chooseDirectory()
                            }
                            .disabled(viewModel.isEditingLocked)

                            Button(L10n.t("访达打开", "Reveal in Finder")) {
                                viewModel.openSharedDirectoryInFinder()
                            }
                        }

                        HStack(spacing: 10) {
                            Text(L10n.t("访问权限：", "Access:"))
                                .font(.system(size: 12))
                                .foregroundColor(.secondary)
                            Picker("", selection: $viewModel.config.permission) {
                                ForEach(AccessPermission.allCases) { perm in
                                    Text(perm.displayName).tag(perm)
                                }
                            }
                            .labelsHidden()
                            .disabled(viewModel.isEditingLocked)

                            Button(L10n.t("存为预设", "Save Preset")) {
                                viewModel.saveCurrentAsPreset()
                            }
                            .disabled(viewModel.isEditingLocked)
                        }

                        if !viewModel.presets.isEmpty {
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 6) {
                                    Text(L10n.t("常用预设：", "Presets:"))
                                        .font(.system(size: 11))
                                        .foregroundColor(.secondary)
                                    ForEach(viewModel.presets) { preset in
                                        HStack(spacing: 4) {
                                            Button(action: {
                                                viewModel.applyPreset(preset)
                                            }) {
                                                Text(preset.name)
                                                    .font(.system(size: 11))
                                            }
                                            .buttonStyle(PlainButtonStyle())
                                            .disabled(viewModel.isEditingLocked)

                                            if !viewModel.isEditingLocked {
                                                Button(action: {
                                                    viewModel.removePreset(id: preset.id)
                                                }) {
                                                    Image(systemName: "xmark")
                                                        .font(.system(size: 8, weight: .bold))
                                                        .foregroundColor(.secondary)
                                                }
                                                .buttonStyle(PlainButtonStyle())
                                            }
                                        }
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 4)
                                        .background(
                                            preset.path == viewModel.config.rootDirectory && preset.permission == viewModel.config.permission
                                                ? Color.accentColor.opacity(0.18)
                                                : Color.secondary.opacity(0.1)
                                        )
                                        .cornerRadius(5)
                                    }
                                }
                            }
                        }
                    }
                }

                // 2. 协议与端口配置
                sectionBox(title: L10n.t("协议与端口设置", "Protocols & Ports"), icon: "network") {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 12) {
                            Toggle(L10n.t("启用 FTP", "Enable FTP"), isOn: $viewModel.config.enableFTP)
                                .frame(width: 110, alignment: .leading)
                                .disabled(viewModel.isEditingLocked)

                            Text(L10n.t("端口", "Port"))
                                .font(.system(size: 12))
                                .foregroundColor(.secondary)
                            TextField("21", text: $viewModel.ftpPortText)
                                .textFieldStyle(RoundedBorderTextFieldStyle())
                                .frame(width: 66)
                                .disabled(viewModel.isEditingLocked || !viewModel.config.enableFTP)

                            Text(L10n.t("被动端口段", "Passive Ports"))
                                .font(.system(size: 12))
                                .foregroundColor(.secondary)
                            TextField("50000", text: $viewModel.pasvStartText)
                                .textFieldStyle(RoundedBorderTextFieldStyle())
                                .frame(width: 66)
                                .disabled(viewModel.isEditingLocked || !viewModel.config.enableFTP)
                            Text("-")
                                .foregroundColor(.secondary)
                            TextField("50100", text: $viewModel.pasvEndText)
                                .textFieldStyle(RoundedBorderTextFieldStyle())
                                .frame(width: 66)
                                .disabled(viewModel.isEditingLocked || !viewModel.config.enableFTP)

                            Spacer()

                            Toggle(L10n.t("允许匿名登录", "Allow Anonymous"), isOn: $viewModel.config.ftpAllowAnonymous)
                                .disabled(viewModel.isEditingLocked || !viewModel.config.enableFTP)
                        }

                        HStack(spacing: 12) {
                            Toggle(L10n.t("启用 SFTP", "Enable SFTP"), isOn: $viewModel.config.enableSFTP)
                                .frame(width: 110, alignment: .leading)
                                .disabled(viewModel.isEditingLocked)

                            Text(L10n.t("端口", "Port"))
                                .font(.system(size: 12))
                                .foregroundColor(.secondary)
                            TextField("22", text: $viewModel.sftpPortText)
                                .textFieldStyle(RoundedBorderTextFieldStyle())
                                .frame(width: 66)
                                .disabled(viewModel.isEditingLocked || !viewModel.config.enableSFTP)

                            Text(L10n.t("（SSHv2 Curve25519 + Ed25519 + AES-GCM/CTR）", "(SSHv2 Curve25519 + Ed25519 + AES-GCM/CTR)"))
                                .font(.system(size: 11))
                                .foregroundColor(.secondary)

                            Spacer()

                            Toggle(L10n.t("允许免密登录", "Allow No-Password"), isOn: $viewModel.config.sftpAllowAnonymous)
                                .disabled(viewModel.isEditingLocked || !viewModel.config.enableSFTP)
                        }

                        if ((viewModel.config.enableFTP && viewModel.config.ftpAllowAnonymous)
                            || (viewModel.config.enableSFTP && viewModel.config.sftpAllowAnonymous))
                            && viewModel.config.permission != .readOnly {
                            HStack(spacing: 6) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .foregroundColor(.red)
                                Text(
                                    L10n.t(
                                        "安全提醒：当前已开启匿名/免密登录且目录允许写入（\(viewModel.config.permission.shortName)），同网段任意设备均可免密写入。如仅需分发文件，建议将权限切换为「只读」。",
                                        "Security Notice: Anonymous/no-password access is enabled with write permission (\(viewModel.config.permission.shortName)). Any device on your LAN can write files. Switch to Read-Only if you only need to share files."
                                    )
                                )
                                .font(.system(size: 11))
                                .foregroundColor(.red)
                            }
                            .padding(8)
                            .background(Color.red.opacity(0.08))
                            .cornerRadius(6)
                        }

                        if viewModel.needsPrivilegeForCurrentPorts {
                            HStack(spacing: 6) {
                                Image(systemName: "lock.shield")
                                    .foregroundColor(.orange)
                                Text(
                                    L10n.t(
                                        "当前包含 1024 以下默认端口，启动时将弹出一次系统管理员授权确认；文件服务本身仍以普通用户权限运行。改为 2121 / 2222 等高位端口可免授权直接启动。",
                                        "Ports below 1024 require a one-time macOS administrator prompt on startup; the file server itself still runs as your standard user. Switch to ports like 2121 / 2222 to start without elevation."
                                    )
                                )
                                .font(.system(size: 11))
                                .foregroundColor(.secondary)
                            }
                            .padding(8)
                            .background(Color.orange.opacity(0.08))
                            .cornerRadius(6)
                        }
                    }
                }

                // 3. 认证与运行选项
                sectionBox(title: L10n.t("账号安全与系统选项", "Authentication & Options"), icon: "key.fill") {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 10) {
                            Text(L10n.t("用户名", "Username"))
                                .font(.system(size: 12))
                                .foregroundColor(.secondary)
                            TextField("share", text: $viewModel.config.username)
                                .textFieldStyle(RoundedBorderTextFieldStyle())
                                .frame(width: 130)
                                .disabled(viewModel.isEditingLocked)

                            Text(L10n.t("密码", "Password"))
                                .font(.system(size: 12))
                                .foregroundColor(.secondary)

                            Group {
                                if showPassword {
                                    TextField(L10n.t("密码", "Password"), text: $viewModel.config.password)
                                } else {
                                    SecureField(L10n.t("密码", "Password"), text: $viewModel.config.password)
                                }
                            }
                            .textFieldStyle(RoundedBorderTextFieldStyle())
                            .frame(width: 150)
                            .disabled(viewModel.isEditingLocked)

                            Button(showPassword ? L10n.t("隐藏", "Hide") : L10n.t("显示", "Show")) {
                                showPassword.toggle()
                            }
                            Button(L10n.t("随机生成", "Random")) {
                                viewModel.regeneratePassword()
                            }
                            .disabled(viewModel.isEditingLocked)

                            Button(L10n.t("复制账密", "Copy Credentials")) {
                                let credsText = L10n.t(
                                    "用户名: \(viewModel.config.username)\n密码: \(viewModel.config.password)",
                                    "Username: \(viewModel.config.username)\nPassword: \(viewModel.config.password)"
                                )
                                viewModel.copyToClipboard(
                                    credsText,
                                    label: L10n.t("用户名与密码", "credentials")
                                )
                            }

                            Spacer()
                        }

                        HStack(spacing: 18) {
                            Toggle(L10n.t("服务运行时阻止系统休眠", "Prevent sleep while running"), isOn: $viewModel.config.preventSleep)
                                .disabled(viewModel.isEditingLocked)
                            Toggle(L10n.t("启用 Bonjour 局域网广播", "Enable Bonjour discovery"), isOn: $viewModel.config.enableBonjour)
                                .disabled(viewModel.isEditingLocked)
                            Spacer()
                            Button(showPublicKeys ? L10n.t("收起 SFTP 公钥", "Hide SSH Keys") : L10n.t("配置 SFTP 公钥 (可选)", "SSH Public Keys (Optional)")) {
                                showPublicKeys.toggle()
                            }
                        }

                        // 实时限速控制（运行中也可随时热调整）
                        HStack(spacing: 12) {
                            Text(L10n.t("下载限速", "Download Limit"))
                                .font(.system(size: 12))
                                .foregroundColor(.secondary)
                            Picker("", selection: Binding(
                                get: { viewModel.config.maxDownloadSpeedMBps },
                                set: {
                                    viewModel.config.maxDownloadSpeedMBps = $0
                                    viewModel.applyLiveSpeedLimits()
                                }
                            )) {
                                Text(L10n.t("不限速", "Unlimited")).tag(0.0)
                                Text("1 MB/s").tag(1.0)
                                Text("5 MB/s").tag(5.0)
                                Text("10 MB/s").tag(10.0)
                                Text("25 MB/s").tag(25.0)
                                Text("50 MB/s").tag(50.0)
                                Text("100 MB/s").tag(100.0)
                            }
                            .labelsHidden()
                            .frame(width: 118)

                            Text(L10n.t("上传限速", "Upload Limit"))
                                .font(.system(size: 12))
                                .foregroundColor(.secondary)
                            Picker("", selection: Binding(
                                get: { viewModel.config.maxUploadSpeedMBps },
                                set: {
                                    viewModel.config.maxUploadSpeedMBps = $0
                                    viewModel.applyLiveSpeedLimits()
                                }
                            )) {
                                Text(L10n.t("不限速", "Unlimited")).tag(0.0)
                                Text("1 MB/s").tag(1.0)
                                Text("5 MB/s").tag(5.0)
                                Text("10 MB/s").tag(10.0)
                                Text("25 MB/s").tag(25.0)
                                Text("50 MB/s").tag(50.0)
                                Text("100 MB/s").tag(100.0)
                            }
                            .labelsHidden()
                            .frame(width: 118)

                            Text(L10n.t("（支持运行中实时调整，FTP / SFTP 统一生效）", "(Applies live to both FTP & SFTP)"))
                                .font(.system(size: 11))
                                .foregroundColor(.secondary)
                            Spacer()
                        }

                        if showPublicKeys {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(L10n.t("授权 SSH 公钥（每行一条 OpenSSH ssh-ed25519 公钥）：", "Authorized SSH Public Keys (one OpenSSH ssh-ed25519 key per line):"))
                                    .font(.system(size: 11))
                                    .foregroundColor(.secondary)
                                TextEditor(text: $viewModel.config.authorizedPublicKeys)
                                    .font(.system(size: 11, design: .monospaced))
                                    .frame(height: 64)
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 4)
                                            .stroke(Color.secondary.opacity(0.25), lineWidth: 1)
                                    )
                                    .disabled(viewModel.isEditingLocked)
                            }
                        }
                    }
                }

                // 4. 多网卡监听与连接地址
                sectionBox(title: L10n.t("多网卡监听与设备接入地址", "Network Interfaces & Connection URLs"), icon: "wifi") {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 10) {
                            Text(L10n.t("监听网卡：", "Listen on:"))
                                .font(.system(size: 12))
                                .foregroundColor(.secondary)

                            Picker("", selection: $viewModel.config.bindAddress) {
                                Text(L10n.t("全部网卡（0.0.0.0 — 自动列出全部接入地址）", "All Interfaces (0.0.0.0 — List All Addresses)")).tag("0.0.0.0")
                                ForEach(viewModel.interfaces) { iface in
                                    Text(iface.label).tag(iface.ipAddress)
                                }
                                if viewModel.config.bindAddress != "0.0.0.0"
                                    && !viewModel.interfaces.contains(where: { $0.ipAddress == viewModel.config.bindAddress }) {
                                    Text(L10n.t("离线网卡 — \(viewModel.config.bindAddress)", "Offline Interface — \(viewModel.config.bindAddress)")).tag(viewModel.config.bindAddress)
                                }
                            }
                            .labelsHidden()
                            .disabled(viewModel.isEditingLocked)

                            Button(action: { viewModel.refreshInterfaces() }) {
                                Image(systemName: "arrow.clockwise")
                            }
                            .help(L10n.t("刷新本机活跃网卡", "Refresh active network interfaces"))
                        }

                        if let offlineWarn = viewModel.boundInterfaceOfflineWarning {
                            HStack(spacing: 6) {
                                Image(systemName: "wifi.exclamationmark")
                                    .foregroundColor(.orange)
                                Text(offlineWarn)
                                    .font(.system(size: 11))
                                    .foregroundColor(.orange)
                            }
                            .padding(8)
                            .background(Color.orange.opacity(0.1))
                            .cornerRadius(6)
                        }

                        VStack(spacing: 8) {
                            ForEach(viewModel.displayInterfaces) { iface in
                                interfaceAddressRow(iface)
                            }
                        }
                    }
                }
            }
            .padding(18)
        }
    }

    private func interfaceAddressRow(_ iface: NetworkInterfaceInfo) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Image(systemName: iface.isVPN ? "lock.shield" : "desktopcomputer")
                    .foregroundColor(iface.isVPN ? .purple : .blue)
                Text("\(iface.displayName) (\(iface.bsdName))")
                    .font(.system(size: 12, weight: .semibold))
                Text(iface.ipAddress)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundColor(.secondary)
                Spacer()
            }

            if viewModel.config.enableFTP {
                let addr = viewModel.ftpAddress(ip: iface.ipAddress)
                HStack(spacing: 8) {
                    Text("FTP")
                        .font(.system(size: 10, weight: .bold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.blue.opacity(0.15))
                        .foregroundColor(.blue)
                        .cornerRadius(4)
                    Text(addr)
                        .font(.system(size: 12, design: .monospaced))
                    Spacer()
                    Button(L10n.t("复制地址", "Copy URL")) {
                        viewModel.copyToClipboard(addr, label: L10n.t("FTP 地址", "FTP URL"))
                    }
                    Button(L10n.t("二维码", "QR Code")) {
                        qrTarget = QRPopoverTarget(
                            title: L10n.t("FTP 扫码接入（\(iface.displayName)）", "FTP QR Code (\(iface.displayName))"),
                            displayURL: addr,
                            payload: viewModel.qrPayload(ip: iface.ipAddress, proto: .ftp)
                        )
                    }
                }
            }

            if viewModel.config.enableSFTP {
                let addr = viewModel.sftpAddress(ip: iface.ipAddress)
                let cli = viewModel.sftpCommand(ip: iface.ipAddress)
                HStack(spacing: 8) {
                    Text("SFTP")
                        .font(.system(size: 10, weight: .bold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.green.opacity(0.15))
                        .foregroundColor(.green)
                        .cornerRadius(4)
                    Text(addr)
                        .font(.system(size: 12, design: .monospaced))
                    Spacer()
                    Button(L10n.t("复制命令", "Copy CLI")) {
                        viewModel.copyToClipboard(cli, label: L10n.t("SFTP 命令", "SFTP command"))
                    }
                    Button(L10n.t("复制地址", "Copy URL")) {
                        viewModel.copyToClipboard(addr, label: L10n.t("SFTP 地址", "SFTP URL"))
                    }
                    Button(L10n.t("二维码", "QR Code")) {
                        qrTarget = QRPopoverTarget(
                            title: L10n.t("SFTP 扫码接入（\(iface.displayName)）", "SFTP QR Code (\(iface.displayName))"),
                            displayURL: addr,
                            payload: viewModel.qrPayload(ip: iface.ipAddress, proto: .sftp)
                        )
                    }
                }
            }
        }
        .padding(10)
        .background(Color(NSColor.controlBackgroundColor))
        .cornerRadius(6)
        .overlay(
            RoundedRectangle(cornerRadius: 6)
                .stroke(Color.secondary.opacity(0.18), lineWidth: 1)
        )
    }

    // MARK: - Tab 2: 活跃连接列表

    private var activeConnectionsTab: some View {
        Group {
            if viewModel.snapshot.activeConnections.isEmpty {
                VStack(spacing: 10) {
                    Spacer()
                    Image(systemName: "cable.connector.horizontal")
                        .font(.system(size: 32))
                        .foregroundColor(.secondary)
                    Text(viewModel.status.isRunning ? L10n.t("暂无设备接入", "No Connected Clients") : L10n.t("服务器尚未启动", "Server Not Running"))
                        .font(.system(size: 14, weight: .medium))
                        .foregroundColor(.secondary)
                    Text(L10n.t("设备连入后，这里将实时显示来源 IP、当前传输文件和流量统计。", "Connected clients, active file transfers, and traffic stats will appear here in real time."))
                        .font(.system(size: 12))
                        .foregroundColor(.secondary)
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(spacing: 8) {
                        ForEach(viewModel.snapshot.activeConnections) { conn in
                            HStack(spacing: 12) {
                                Text(conn.protocolType.rawValue)
                                    .font(.system(size: 11, weight: .bold))
                                    .frame(width: 44)
                                    .padding(.vertical, 3)
                                    .background(conn.protocolType == .ftp ? Color.blue.opacity(0.15) : Color.green.opacity(0.15))
                                    .foregroundColor(conn.protocolType == .ftp ? .blue : .green)
                                    .cornerRadius(4)

                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 8) {
                                        Text(conn.remoteAddress)
                                            .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                        Text(L10n.t("用户：\(conn.username)", "User: \(conn.username)"))
                                            .font(.system(size: 11))
                                            .foregroundColor(.secondary)
                                    }
                                    if let file = conn.currentFile {
                                        Text(L10n.t("正在传输：\(file)", "Transferring: \(file)"))
                                            .font(.system(size: 11))
                                            .foregroundColor(.accentColor)
                                            .lineLimit(1)
                                    } else {
                                        Text(L10n.t("空闲已连接", "Connected (Idle)"))
                                            .font(.system(size: 11))
                                            .foregroundColor(.secondary)
                                    }
                                }

                                Spacer()

                                VStack(alignment: .trailing, spacing: 2) {
                                    Text(L10n.t("下载 \(ByteFormatting.formatBytes(conn.bytesSent))", "Down \(ByteFormatting.formatBytes(conn.bytesSent))"))
                                        .font(.system(size: 11, design: .monospaced))
                                    Text(L10n.t("上传 \(ByteFormatting.formatBytes(conn.bytesReceived))", "Up \(ByteFormatting.formatBytes(conn.bytesReceived))"))
                                        .font(.system(size: 11, design: .monospaced))
                                        .foregroundColor(.secondary)
                                }

                                Button(L10n.t("断开", "Disconnect")) {
                                    viewModel.kickConnection(id: conn.id)
                                }
                            }
                            .padding(10)
                            .background(Color(NSColor.controlBackgroundColor))
                            .cornerRadius(6)
                        }
                    }
                    .padding(16)
                }
            }
        }
    }

    // MARK: - Tab 3: 运行日志

    private var logsTab: some View {
        VStack(spacing: 0) {
            HStack {
                Text(
                    L10n.plural(
                        viewModel.logs.count,
                        zh: "共 \(viewModel.logs.count) 条记录（最多保留最近 500 条）",
                        enSingular: "1 entry (keeps latest 500)",
                        enPlural: "\(viewModel.logs.count) entries (keeps latest 500)"
                    )
                )
                .font(.system(size: 11))
                .foregroundColor(.secondary)
                Spacer()
                Button(L10n.t("复制全部", "Copy All")) {
                    let all = viewModel.logs.map { formatLogLine($0) }.joined(separator: "\n")
                    viewModel.copyToClipboard(all, label: L10n.t("全部日志", "all logs"))
                }
                Button(L10n.t("清空日志", "Clear Logs")) {
                    viewModel.clearLogs()
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)

            Divider()

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    ForEach(viewModel.logs.indices.reversed(), id: \.self) { idx in
                        let entry = viewModel.logs[idx]
                        HStack(alignment: .top, spacing: 8) {
                            Text(Self.logTimeFormatter.string(from: entry.timestamp))
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundColor(.secondary)
                            Text("[\(entry.source)]")
                                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                .foregroundColor(logColor(entry.level))
                                .frame(width: 74, alignment: .leading)
                            Text(entry.message)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundColor(entry.level == .error ? .red : .primary)
                            Spacer(minLength: 0)
                        }
                    }
                }
                .padding(14)
            }
        }
    }

    private func logColor(_ level: LogLevel) -> Color {
        switch level {
        case .info: return .blue
        case .warning: return .orange
        case .error: return .red
        }
    }

    private func formatLogLine(_ entry: LogEntry) -> String {
        "\(Self.logTimeFormatter.string(from: entry.timestamp)) [\(entry.level.rawValue)][\(entry.source)] \(entry.message)"
    }

    private static let logTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    // MARK: - 通用卡片容器 & 弹窗

    private func sectionBox<Content: View>(title: String, icon: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .foregroundColor(.accentColor)
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
            }
            content()
        }
        .padding(14)
        .background(Color(NSColor.controlBackgroundColor).opacity(0.65))
        .cornerRadius(8)
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(Color.secondary.opacity(0.18), lineWidth: 1)
        )
    }

    private func qrSheet(_ target: QRPopoverTarget) -> some View {
        VStack(spacing: 14) {
            Text(target.title)
                .font(.system(size: 15, weight: .semibold))
            QRCodeImageView(content: target.payload, size: 200)
                .padding(8)
                .background(Color.white)
                .cornerRadius(10)
            Text(target.displayURL)
                .font(.system(size: 12, design: .monospaced))
                .foregroundColor(.secondary)
            Text(L10n.t("二维码已包含当前账号密码，便于手机/平板客户端扫码直连。", "This QR code includes your current credentials for quick mobile/tablet connection."))
                .font(.system(size: 11))
                .foregroundColor(.secondary)
            HStack(spacing: 12) {
                Button(L10n.t("复制含密链接", "Copy URL with Credentials")) {
                    viewModel.copyToClipboard(target.payload, label: L10n.t("含密连接地址", "URL with credentials"))
                }
                Button(L10n.t("关闭", "Close")) {
                    qrTarget = nil
                }
            }
        }
        .padding(24)
        .frame(width: 340)
    }

    private var toastOverlay: some View {
        Group {
            if let msg = viewModel.toastMessage {
                Text(msg)
                    .font(.system(size: 12, weight: .medium))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(Color.black.opacity(0.8))
                    .foregroundColor(.white)
                    .cornerRadius(8)
                    .padding(.bottom, 16)
            }
        }
    }
}
