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
        VStack(spacing: 0) {
            headerBar
            Divider()
            statusMetricsStrip
            Divider()
            contentTabs
        }
        .frame(minWidth: 820, minHeight: 620)
        .overlay(toastOverlay, alignment: .bottom)
        .sheet(item: $qrTarget) { target in
            qrSheet(target)
        }
    }

    // MARK: - 顶部控制栏

    private var headerBar: some View {
        HStack(spacing: 14) {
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

            Button(action: {
                viewModel.toggleServer()
            }) {
                HStack(spacing: 5) {
                    Image(systemName: viewModel.status.isRunning ? "stop.fill" : "play.fill")
                    Text(viewModel.status.isRunning ? "停止服务器" : "启动服务器")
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
                    Text("退出")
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
                    title: "当前连接",
                    value: "\(viewModel.snapshot.activeConnections.count)",
                    subValue: viewModel.status.isRunning ? "监听中" : "未启动"
                )
                metricCard(
                    icon: "arrow.up.circle.fill",
                    iconColor: .green,
                    title: "设备下载速率",
                    value: ByteFormatting.formatSpeed(viewModel.snapshot.downloadSpeedBps),
                    subValue: "累计 \(ByteFormatting.formatBytes(viewModel.snapshot.totalDownloadedBytes))"
                )
                metricCard(
                    icon: "arrow.down.circle.fill",
                    iconColor: .purple,
                    title: "设备上传速率",
                    value: ByteFormatting.formatSpeed(viewModel.snapshot.uploadSpeedBps),
                    subValue: "累计 \(ByteFormatting.formatBytes(viewModel.snapshot.totalUploadedBytes))"
                )
                metricCard(
                    icon: "folder.fill",
                    iconColor: .orange,
                    title: "权限模式",
                    value: viewModel.config.permission.shortName,
                    subValue: viewModel.config.preventSleep ? "已启用防休眠" : "允许系统休眠"
                )
            }

            if viewModel.status.isRunning {
                SpeedChartView(
                    downloadSamples: viewModel.downloadHistory,
                    uploadSamples: viewModel.uploadHistory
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
                Text("服务配置与接入").tag(0)
                Text("活跃连接 (\(viewModel.snapshot.activeConnections.count))").tag(1)
                Text("运行日志 (\(viewModel.logs.count))").tag(2)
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
                sectionBox(title: "共享目录与读写权限", icon: "folder.badge.gearshape") {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 8) {
                            TextField("共享目录路径", text: $viewModel.config.rootDirectory)
                                .textFieldStyle(RoundedBorderTextFieldStyle())
                                .disabled(viewModel.isEditingLocked)

                            Button("选择目录…") {
                                viewModel.chooseDirectory()
                            }
                            .disabled(viewModel.isEditingLocked)

                            Button("访达打开") {
                                viewModel.openSharedDirectoryInFinder()
                            }
                        }

                        HStack(spacing: 10) {
                            Text("访问权限：")
                                .font(.system(size: 12))
                                .foregroundColor(.secondary)
                            Picker("", selection: $viewModel.config.permission) {
                                ForEach(AccessPermission.allCases) { perm in
                                    Text(perm.displayName).tag(perm)
                                }
                            }
                            .labelsHidden()
                            .disabled(viewModel.isEditingLocked)

                            Button("存为预设") {
                                viewModel.saveCurrentAsPreset()
                            }
                            .disabled(viewModel.isEditingLocked)
                        }

                        if !viewModel.presets.isEmpty {
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 6) {
                                    Text("常用预设：")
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
                sectionBox(title: "协议与端口设置", icon: "network") {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 14) {
                            Toggle("启用 FTP", isOn: $viewModel.config.enableFTP)
                                .frame(width: 95, alignment: .leading)
                                .disabled(viewModel.isEditingLocked)

                            Text("端口")
                                .font(.system(size: 12))
                                .foregroundColor(.secondary)
                            TextField("21", text: $viewModel.ftpPortText)
                                .textFieldStyle(RoundedBorderTextFieldStyle())
                                .frame(width: 66)
                                .disabled(viewModel.isEditingLocked || !viewModel.config.enableFTP)

                            Text("被动端口段")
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

                            Toggle("允许匿名登录", isOn: $viewModel.config.ftpAllowAnonymous)
                                .disabled(viewModel.isEditingLocked || !viewModel.config.enableFTP)
                        }

                        HStack(spacing: 14) {
                            Toggle("启用 SFTP", isOn: $viewModel.config.enableSFTP)
                                .frame(width: 95, alignment: .leading)
                                .disabled(viewModel.isEditingLocked)

                            Text("端口")
                                .font(.system(size: 12))
                                .foregroundColor(.secondary)
                            TextField("22", text: $viewModel.sftpPortText)
                                .textFieldStyle(RoundedBorderTextFieldStyle())
                                .frame(width: 66)
                                .disabled(viewModel.isEditingLocked || !viewModel.config.enableSFTP)

                            Text("（SSHv2 Curve25519 + Ed25519 + AES-GCM/CTR）")
                                .font(.system(size: 11))
                                .foregroundColor(.secondary)

                            Spacer()

                            Toggle("允许免密登录", isOn: $viewModel.config.sftpAllowAnonymous)
                                .disabled(viewModel.isEditingLocked || !viewModel.config.enableSFTP)
                        }

                        if ((viewModel.config.enableFTP && viewModel.config.ftpAllowAnonymous)
                            || (viewModel.config.enableSFTP && viewModel.config.sftpAllowAnonymous))
                            && viewModel.config.permission != .readOnly {
                            HStack(spacing: 6) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .foregroundColor(.red)
                                Text("安全提醒：当前已开启匿名/免密登录且目录允许写入（\(viewModel.config.permission.shortName)），同网段任意设备均可免密写入。如仅需分发文件，建议将权限切换为「只读」。")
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
                                Text("当前包含 1024 以下默认端口，启动时将弹出一次系统管理员授权确认；文件服务本身仍以普通用户权限运行。改为 2121 / 2222 等高位端口可免授权直接启动。")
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
                sectionBox(title: "账号安全与系统选项", icon: "key.fill") {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 12) {
                            Text("用户名")
                                .font(.system(size: 12))
                                .foregroundColor(.secondary)
                            TextField("share", text: $viewModel.config.username)
                                .textFieldStyle(RoundedBorderTextFieldStyle())
                                .frame(width: 140)
                                .disabled(viewModel.isEditingLocked)

                            Text("密码")
                                .font(.system(size: 12))
                                .foregroundColor(.secondary)

                            Group {
                                if showPassword {
                                    TextField("密码", text: $viewModel.config.password)
                                } else {
                                    SecureField("密码", text: $viewModel.config.password)
                                }
                            }
                            .textFieldStyle(RoundedBorderTextFieldStyle())
                            .frame(width: 160)
                            .disabled(viewModel.isEditingLocked)

                            Button(showPassword ? "隐藏" : "显示") {
                                showPassword.toggle()
                            }
                            Button("随机生成") {
                                viewModel.regeneratePassword()
                            }
                            .disabled(viewModel.isEditingLocked)

                            Button("复制账密") {
                                viewModel.copyToClipboard(
                                    "用户名: \(viewModel.config.username)\n密码: \(viewModel.config.password)",
                                    label: "用户名与密码"
                                )
                            }

                            Spacer()
                        }

                        HStack(spacing: 20) {
                            Toggle("服务运行时阻止系统休眠", isOn: $viewModel.config.preventSleep)
                                .disabled(viewModel.isEditingLocked)
                            Toggle("启用 Bonjour 局域网广播", isOn: $viewModel.config.enableBonjour)
                                .disabled(viewModel.isEditingLocked)
                            Spacer()
                            Button(showPublicKeys ? "收起 SFTP 公钥" : "配置 SFTP 公钥 (可选)") {
                                showPublicKeys.toggle()
                            }
                        }

                        // 实时限速控制（运行中也可随时热调整）
                        HStack(spacing: 12) {
                            Text("下载限速")
                                .font(.system(size: 12))
                                .foregroundColor(.secondary)
                            Picker("", selection: Binding(
                                get: { viewModel.config.maxDownloadSpeedMBps },
                                set: {
                                    viewModel.config.maxDownloadSpeedMBps = $0
                                    viewModel.applyLiveSpeedLimits()
                                }
                            )) {
                                Text("不限速").tag(0.0)
                                Text("1 MB/s").tag(1.0)
                                Text("5 MB/s").tag(5.0)
                                Text("10 MB/s").tag(10.0)
                                Text("25 MB/s").tag(25.0)
                                Text("50 MB/s").tag(50.0)
                                Text("100 MB/s").tag(100.0)
                            }
                            .labelsHidden()
                            .frame(width: 110)

                            Text("上传限速")
                                .font(.system(size: 12))
                                .foregroundColor(.secondary)
                            Picker("", selection: Binding(
                                get: { viewModel.config.maxUploadSpeedMBps },
                                set: {
                                    viewModel.config.maxUploadSpeedMBps = $0
                                    viewModel.applyLiveSpeedLimits()
                                }
                            )) {
                                Text("不限速").tag(0.0)
                                Text("1 MB/s").tag(1.0)
                                Text("5 MB/s").tag(5.0)
                                Text("10 MB/s").tag(10.0)
                                Text("25 MB/s").tag(25.0)
                                Text("50 MB/s").tag(50.0)
                                Text("100 MB/s").tag(100.0)
                            }
                            .labelsHidden()
                            .frame(width: 110)

                            Text("（支持运行中实时调整，FTP / SFTP 统一生效）")
                                .font(.system(size: 11))
                                .foregroundColor(.secondary)
                            Spacer()
                        }

                        if showPublicKeys {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("授权 SSH 公钥（每行一条 OpenSSH ssh-ed25519 公钥）：")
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
                sectionBox(title: "多网卡监听与设备接入地址", icon: "wifi") {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 10) {
                            Text("监听网卡：")
                                .font(.system(size: 12))
                                .foregroundColor(.secondary)

                            Picker("", selection: $viewModel.config.bindAddress) {
                                Text("全部网卡（0.0.0.0 — 自动列出全部接入地址）").tag("0.0.0.0")
                                ForEach(viewModel.interfaces) { iface in
                                    Text(iface.label).tag(iface.ipAddress)
                                }
                                if viewModel.config.bindAddress != "0.0.0.0"
                                    && !viewModel.interfaces.contains(where: { $0.ipAddress == viewModel.config.bindAddress }) {
                                    Text("离线网卡 — \(viewModel.config.bindAddress)").tag(viewModel.config.bindAddress)
                                }
                            }
                            .labelsHidden()
                            .disabled(viewModel.isEditingLocked)

                            Button(action: { viewModel.refreshInterfaces() }) {
                                Image(systemName: "arrow.clockwise")
                            }
                            .help("刷新本机活跃网卡")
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
                    Button("复制地址") {
                        viewModel.copyToClipboard(addr, label: "FTP 地址")
                    }
                    Button("二维码") {
                        qrTarget = QRPopoverTarget(
                            title: "FTP 扫码接入（\(iface.displayName)）",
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
                    Button("复制命令") {
                        viewModel.copyToClipboard(cli, label: "SFTP 命令")
                    }
                    Button("复制地址") {
                        viewModel.copyToClipboard(addr, label: "SFTP 地址")
                    }
                    Button("二维码") {
                        qrTarget = QRPopoverTarget(
                            title: "SFTP 扫码接入（\(iface.displayName)）",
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
                    Text(viewModel.status.isRunning ? "暂无设备接入" : "服务器尚未启动")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundColor(.secondary)
                    Text("设备连入后，这里将实时显示来源 IP、当前传输文件和流量统计。")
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
                                        Text("用户：\(conn.username)")
                                            .font(.system(size: 11))
                                            .foregroundColor(.secondary)
                                    }
                                    if let file = conn.currentFile {
                                        Text("正在传输：\(file)")
                                            .font(.system(size: 11))
                                            .foregroundColor(.accentColor)
                                            .lineLimit(1)
                                    } else {
                                        Text("空闲已连接")
                                            .font(.system(size: 11))
                                            .foregroundColor(.secondary)
                                    }
                                }

                                Spacer()

                                VStack(alignment: .trailing, spacing: 2) {
                                    Text("下载 \(ByteFormatting.formatBytes(conn.bytesSent))")
                                        .font(.system(size: 11, design: .monospaced))
                                    Text("上传 \(ByteFormatting.formatBytes(conn.bytesReceived))")
                                        .font(.system(size: 11, design: .monospaced))
                                        .foregroundColor(.secondary)
                                }

                                Button("断开") {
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
                Text("共 \(viewModel.logs.count) 条记录（最多保留最近 500 条）")
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                Spacer()
                Button("复制全部") {
                    let all = viewModel.logs.map { formatLogLine($0) }.joined(separator: "\n")
                    viewModel.copyToClipboard(all, label: "全部日志")
                }
                Button("清空日志") {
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
                                .frame(width: 52, alignment: .leading)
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
            Text("二维码已包含当前账号密码，便于手机/平板客户端扫码直连。")
                .font(.system(size: 11))
                .foregroundColor(.secondary)
            HStack(spacing: 12) {
                Button("复制含密链接") {
                    viewModel.copyToClipboard(target.payload, label: "含密连接地址")
                }
                Button("关闭") {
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
