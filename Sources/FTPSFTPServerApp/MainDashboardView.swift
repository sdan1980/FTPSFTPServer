import SwiftUI
import AppKit
import ServerCore

struct QRPopoverTarget: Identifiable {
    let id = UUID()
    let title: String
    let protocolName: String
    let displayURL: String
    let payload: String
}

private enum DashboardSection: Int, CaseIterable, Identifiable {
    case overview = 0
    case server = 1
    case security = 2
    case clients = 3
    case logs = 4

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .overview: return L10n.t("概览与接入", "Overview & Access")
        case .server: return L10n.t("目录与协议", "Folder & Protocols")
        case .security: return L10n.t("安全与限速", "Security & Limits")
        case .clients: return L10n.t("活跃连接", "Active Clients")
        case .logs: return L10n.t("运行日志", "Activity Logs")
        }
    }

    var subtitle: String {
        switch self {
        case .overview: return L10n.t("实时传输速率、多网卡监听与客户端接入地址", "Real-time throughput, network interfaces, and connection URLs")
        case .server: return L10n.t("共享文件夹、读写权限、常用预设及 FTP / SFTP 端口", "Shared folder, permissions, presets, and FTP / SFTP ports")
        case .security: return L10n.t("账号密码、SSH 公钥认证、实时限速与系统选项", "Credentials, SSH public keys, live bandwidth limits, and system options")
        case .clients: return L10n.t("查看已连入的局域网设备、正在传输的文件及流量明细", "Inspect connected devices, active file transfers, and session traffic")
        case .logs: return L10n.t("查看连接认证、文件读写与系统状态事件记录", "Monitor authentication, file transfers, and server lifecycle events")
        }
    }

    var icon: String {
        switch self {
        case .overview: return "gauge"
        case .server: return "folder.badge.gearshape"
        case .security: return "lock.shield"
        case .clients: return "person.2"
        case .logs: return "doc.text.magnifyingglass"
        }
    }

    var iconColor: Color {
        switch self {
        case .overview: return .blue
        case .server: return .orange
        case .security: return .green
        case .clients: return .purple
        case .logs: return .gray
        }
    }
}

private enum LogFilterMode: Int, CaseIterable {
    case all = 0
    case issuesOnly = 1
}

public struct MainDashboardView: View {
    @ObservedObject var viewModel: AppViewModel

    @State private var selectedSection: DashboardSection = .overview
    @State private var showPassword: Bool = false
    @State private var showPublicKeys: Bool = false
    @State private var logFilter: LogFilterMode = .all
    @State private var qrTarget: QRPopoverTarget? = nil

    public init(viewModel: AppViewModel) {
        self.viewModel = viewModel
    }

    public var body: some View {
        let _ = viewModel.appLanguage
        return HStack(spacing: 0) {
            sidebarPane
                .frame(width: HIGTheme.sidebarWidth)

            Divider()

            detailPane
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(HIGTheme.canvasBackground)
        }
        .frame(minWidth: 900, minHeight: 620)
        .overlay(toastOverlay, alignment: .bottom)
        .sheet(item: $qrTarget) { target in
            qrSheet(target)
        }
    }

    // MARK: - 左侧原生毛玻璃侧边栏

    private var sidebarPane: some View {
        VStack(alignment: .leading, spacing: 0) {
            // 为 macOS 一体化窗口红黄绿交通灯留出标准顶部安全区
            Spacer()
                .frame(height: 36)

            // 品牌与运行态摘要
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 7)
                            .fill(Color.accentColor.opacity(0.14))
                            .frame(width: 28, height: 28)
                        Image(systemName: "externaldrive.connected.to.line.below")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundColor(.accentColor)
                    }
                    VStack(alignment: .leading, spacing: 1) {
                        Text("FTP & SFTP")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundColor(.primary)
                        Text(L10n.t("局域网文件服务", "LAN File Server"))
                            .font(.system(size: 10))
                            .foregroundColor(.secondary)
                    }
                }

                HIGStatusBadge(
                    text: sidebarStatusLabel,
                    color: statusColor,
                    showDot: true
                )
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 14)

            Divider()
                .padding(.horizontal, 12)
                .padding(.bottom, 10)

            // 导航分组
            VStack(alignment: .leading, spacing: 3) {
                Text(L10n.t("工作台", "WORKSPACE"))
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(.secondary)
                    .padding(.horizontal, 10)
                    .padding(.bottom, 4)

                ForEach(DashboardSection.allCases) { section in
                    HIGSidebarRow(
                        title: section.title,
                        icon: section.icon,
                        iconColor: section.iconColor,
                        badgeCount: badgeCount(for: section),
                        isSelected: selectedSection == section
                    ) {
                        selectedSection = section
                    }
                }
            }
            .padding(.horizontal, 10)

            Spacer()

            // 运行中紧凑速率指示器
            if viewModel.status.isRunning {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Image(systemName: "arrow.up.circle.fill")
                            .font(.system(size: 10))
                            .foregroundColor(.green)
                        Text(L10n.t("下载", "Down"))
                            .font(.caption2)
                            .foregroundColor(.secondary)
                        Spacer()
                        Text(ByteFormatting.formatSpeed(viewModel.snapshot.downloadSpeedBps))
                            .font(.system(size: 11, weight: .medium, design: .monospaced))
                            .foregroundColor(.primary)
                    }
                    HStack {
                        Image(systemName: "arrow.down.circle.fill")
                            .font(.system(size: 10))
                            .foregroundColor(.purple)
                        Text(L10n.t("上传", "Up"))
                            .font(.caption2)
                            .foregroundColor(.secondary)
                        Spacer()
                        Text(ByteFormatting.formatSpeed(viewModel.snapshot.uploadSpeedBps))
                            .font(.system(size: 11, weight: .medium, design: .monospaced))
                            .foregroundColor(.primary)
                    }
                }
                .padding(10)
                .background(Color(NSColor.controlBackgroundColor).opacity(0.65))
                .cornerRadius(8)
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(HIGTheme.hairlineBorder, lineWidth: 0.75)
                )
                .padding(.horizontal, 12)
                .padding(.bottom, 10)
            }

            Divider()
                .padding(.horizontal, 12)

            // 底部语言切换与退出栏
            HStack(spacing: 8) {
                Menu {
                    ForEach(AppLanguage.allCases) { lang in
                        Button(action: {
                            viewModel.setLanguage(lang)
                        }) {
                            Text(viewModel.appLanguage == lang ? "✓ \(lang.menuDisplayName)" : lang.menuDisplayName)
                        }
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "globe")
                            .font(.system(size: 12))
                        Text(viewModel.appLanguage.shortBadge)
                            .font(.system(size: 12))
                    }
                    .foregroundColor(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(Color(NSColor.quaternaryLabelColor).opacity(0.28))
                    .cornerRadius(6)
                }
                .menuStyle(BorderlessButtonMenuStyle())
                .fixedSize()
                .help(L10n.t("切换界面语言", "Switch language"))

                Spacer()

                Button(action: {
                    viewModel.requestQuitApp()
                }) {
                    HStack(spacing: 4) {
                        Image(systemName: "power")
                            .font(.system(size: 11))
                        Text(L10n.t("退出", "Quit"))
                            .font(.system(size: 12))
                    }
                    .foregroundColor(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(Color(NSColor.quaternaryLabelColor).opacity(0.28))
                    .cornerRadius(6)
                }
                .buttonStyle(PlainButtonStyle())
                .help(L10n.t("退出应用并停止所有服务", "Quit app and stop all servers"))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 12)
        }
        .background(VisualEffectBackground(material: .sidebar, blendingMode: .behindWindow))
    }

    private func badgeCount(for section: DashboardSection) -> Int? {
        switch section {
        case .clients:
            return viewModel.snapshot.activeConnections.count
        case .logs:
            let issueCount = viewModel.logs.filter { $0.level != .info }.count
            return issueCount > 0 ? issueCount : nil
        default:
            return nil
        }
    }

    private var sidebarStatusLabel: String {
        switch viewModel.status {
        case .running: return L10n.t("服务运行中", "Running")
        case .starting: return L10n.t("启动中…", "Starting…")
        case .stopped: return L10n.t("服务已停止", "Stopped")
        case .error: return L10n.t("启动失败", "Error")
        }
    }

    private var statusColor: Color {
        switch viewModel.status {
        case .running: return .green
        case .starting: return .orange
        case .stopped: return .gray
        case .error: return .red
        }
    }

    // MARK: - 右侧统一标题栏与主内容区

    private var detailPane: some View {
        VStack(spacing: 0) {
            unifiedHeaderBar
            Divider()

            if case .error(let errMsg) = viewModel.status {
                HIGBanner(
                    icon: "exclamationmark.octagon.fill",
                    tint: .red,
                    text: L10n.t("启动失败：\(errMsg)", "Failed to start: \(errMsg)")
                )
                .padding(.horizontal, HIGTheme.pagePadding)
                .padding(.top, 12)
            }

            sectionContent
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var unifiedHeaderBar: some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text(selectedSection.title)
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundColor(.primary)
                Text(selectedSection.subtitle)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }

            Spacer()

            if viewModel.isEditingLocked && (selectedSection == .server || selectedSection == .security) {
                HIGStatusBadge(
                    text: L10n.t("运行中（部分配置锁定）", "Running (Config Locked)"),
                    color: .orange,
                    showDot: false
                )
            }

            HIGPrimaryButton(
                title: viewModel.status.isRunning
                    ? L10n.t("停止服务器", "Stop Server")
                    : (viewModel.status == .starting ? L10n.t("启动中…", "Starting…") : L10n.t("启动服务器", "Start Server")),
                icon: viewModel.status.isRunning ? "stop.fill" : "play.fill",
                tint: viewModel.status.isRunning ? .orange : .accentColor,
                isLoading: viewModel.status == .starting,
                isDisabled: viewModel.status == .starting
            ) {
                viewModel.toggleServer()
            }
        }
        .padding(.horizontal, HIGTheme.pagePadding)
        .padding(.top, 18)
        .padding(.bottom, 12)
        .background(HIGTheme.canvasBackground)
    }

    @ViewBuilder
    private var sectionContent: some View {
        switch selectedSection {
        case .overview:
            overviewPage
        case .server:
            serverConfigPage
        case .security:
            securityConfigPage
        case .clients:
            activeClientsPage
        case .logs:
            logsPage
        }
    }

    // MARK: - 分区 1：概览与接入

    private var overviewPage: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                // 四宫格核心实时指标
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
                        title: L10n.t("下载速率", "Download"),
                        value: ByteFormatting.formatSpeed(viewModel.snapshot.downloadSpeedBps),
                        subValue: L10n.t("累计 \(ByteFormatting.formatBytes(viewModel.snapshot.totalDownloadedBytes))", "Total \(ByteFormatting.formatBytes(viewModel.snapshot.totalDownloadedBytes))")
                    )
                    metricCard(
                        icon: "arrow.down.circle.fill",
                        iconColor: .purple,
                        title: L10n.t("上传速率", "Upload"),
                        value: ByteFormatting.formatSpeed(viewModel.snapshot.uploadSpeedBps),
                        subValue: L10n.t("累计 \(ByteFormatting.formatBytes(viewModel.snapshot.totalUploadedBytes))", "Total \(ByteFormatting.formatBytes(viewModel.snapshot.totalUploadedBytes))")
                    )
                    metricCard(
                        icon: "folder.fill",
                        iconColor: .orange,
                        title: L10n.t("共享权限", "Permission"),
                        value: viewModel.config.permission.shortName,
                        subValue: viewModel.config.preventSleep ? L10n.t("防休眠已开", "Sleep Prevented") : L10n.t("允许休眠", "Sleep Allowed")
                    )
                }

                // 60 秒实时速率趋势图
                SpeedChartView(
                    downloadSamples: viewModel.downloadHistory,
                    uploadSamples: viewModel.uploadHistory,
                    isRunning: viewModel.status.isRunning,
                    language: L10n.effectiveLanguage
                )

                // 当前共享摘要条
                HIGSection(title: L10n.t("当前服务摘要", "Active Summary")) {
                    HIGSettingRow(
                        title: L10n.t("共享目录", "Shared Folder"),
                        subtitle: viewModel.config.rootDirectory,
                        icon: "folder.fill",
                        iconColor: .blue
                    ) {
                        HStack(spacing: 8) {
                            Button(L10n.t("访达打开", "Reveal")) {
                                viewModel.openSharedDirectoryInFinder()
                            }
                            Button(L10n.t("调整配置", "Configure")) {
                                selectedSection = .server
                            }
                        }
                    }
                }

                // 多网卡监听与接入地址
                HIGSection(
                    title: L10n.t("多网卡监听与接入地址", "Network Interfaces & Connection URLs"),
                    footer: L10n.t(
                        "默认监听全部网卡 (0.0.0.0)，同一局域网下的手机、平板或电脑任选对应网段地址即可接入。",
                        "Listens on all interfaces (0.0.0.0) by default. Connect from any device on the same LAN using the matching interface address."
                    )
                ) {
                    HIGSettingRow(
                        title: L10n.t("监听网卡", "Listen Interface"),
                        icon: "wifi",
                        iconColor: .blue
                    ) {
                        HStack(spacing: 8) {
                            Picker("", selection: $viewModel.config.bindAddress) {
                                Text(L10n.t("全部网卡（0.0.0.0）", "All Interfaces (0.0.0.0)")).tag("0.0.0.0")
                                ForEach(viewModel.interfaces) { iface in
                                    Text(iface.label).tag(iface.ipAddress)
                                }
                                if viewModel.config.bindAddress != "0.0.0.0"
                                    && !viewModel.interfaces.contains(where: { $0.ipAddress == viewModel.config.bindAddress }) {
                                    Text(L10n.t("离线网卡 — \(viewModel.config.bindAddress)", "Offline — \(viewModel.config.bindAddress)")).tag(viewModel.config.bindAddress)
                                }
                            }
                            .labelsHidden()
                            .frame(minWidth: 220, maxWidth: 300)
                            .disabled(viewModel.isEditingLocked)

                            Button(action: { viewModel.refreshInterfaces() }) {
                                Image(systemName: "arrow.clockwise")
                            }
                            .help(L10n.t("刷新本机活跃网卡", "Refresh active network interfaces"))
                        }
                    }

                    if let offlineWarn = viewModel.boundInterfaceOfflineWarning {
                        HIGDivider()
                        HIGBanner(icon: "wifi.exclamationmark", tint: .orange, text: offlineWarn)
                            .padding(12)
                    }

                    ForEach(viewModel.displayInterfaces) { iface in
                        HIGDivider()
                        interfaceAddressBlock(iface)
                    }
                }
            }
            .padding(HIGTheme.pagePadding)
        }
    }

    private func metricCard(icon: String, iconColor: Color, title: String, value: String, subValue: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(iconColor)
                Text(title)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }

            Text(value)
                .font(.system(size: 16, weight: .semibold, design: .monospaced))
                .foregroundColor(.primary)
                .lineLimit(1)

            Text(subValue)
                .font(.caption2)
                .foregroundColor(.secondary)
                .lineLimit(1)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(HIGTheme.cardBackground)
        .cornerRadius(HIGTheme.cardCornerRadius)
        .overlay(
            RoundedRectangle(cornerRadius: HIGTheme.cardCornerRadius)
                .stroke(HIGTheme.hairlineBorder, lineWidth: 0.75)
        )
    }

    private func interfaceAddressBlock(_ iface: NetworkInterfaceInfo) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: iface.isVPN ? "lock.shield.fill" : "network")
                    .font(.system(size: 12))
                    .foregroundColor(iface.isVPN ? .purple : .accentColor)
                Text(iface.displayName)
                    .font(.system(size: 12, weight: .semibold))
                Text("(\(iface.bsdName))")
                    .font(.caption)
                    .foregroundColor(.secondary)
                Spacer()
                Text(iface.ipAddress)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(.secondary)
            }

            if viewModel.config.enableFTP {
                let addr = viewModel.ftpAddress(ip: iface.ipAddress)
                HStack(spacing: 8) {
                    HIGStatusBadge(text: "FTP", color: .blue, showDot: false)
                        .frame(width: 48, alignment: .leading)
                    Text(addr)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundColor(.primary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                    Button(L10n.t("复制地址", "Copy URL")) {
                        viewModel.copyToClipboard(addr, label: L10n.t("FTP 地址", "FTP URL"))
                    }
                    Button(action: {
                        qrTarget = QRPopoverTarget(
                            title: L10n.t("FTP 扫码接入（\(iface.displayName)）", "FTP QR Code (\(iface.displayName))"),
                            protocolName: "FTP",
                            displayURL: addr,
                            payload: viewModel.qrPayload(ip: iface.ipAddress, proto: .ftp)
                        )
                    }) {
                        Image(systemName: "qrcode")
                    }
                    .help(L10n.t("显示二维码", "Show QR Code"))
                }
            }

            if viewModel.config.enableSFTP {
                let addr = viewModel.sftpAddress(ip: iface.ipAddress)
                let cli = viewModel.sftpCommand(ip: iface.ipAddress)
                HStack(spacing: 8) {
                    HIGStatusBadge(text: "SFTP", color: .green, showDot: false)
                        .frame(width: 48, alignment: .leading)
                    Text(addr)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundColor(.primary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                    Button(L10n.t("复制命令", "Copy CLI")) {
                        viewModel.copyToClipboard(cli, label: L10n.t("SFTP 命令", "SFTP command"))
                    }
                    Button(L10n.t("复制地址", "Copy URL")) {
                        viewModel.copyToClipboard(addr, label: L10n.t("SFTP 地址", "SFTP URL"))
                    }
                    Button(action: {
                        qrTarget = QRPopoverTarget(
                            title: L10n.t("SFTP 扫码接入（\(iface.displayName)）", "SFTP QR Code (\(iface.displayName))"),
                            protocolName: "SFTP",
                            displayURL: addr,
                            payload: viewModel.qrPayload(ip: iface.ipAddress, proto: .sftp)
                        )
                    }) {
                        Image(systemName: "qrcode")
                    }
                    .help(L10n.t("显示二维码", "Show QR Code"))
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
    }

    // MARK: - 分区 2：目录与协议

    private var serverConfigPage: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                // 共享目录与权限
                HIGSection(
                    title: L10n.t("共享目录与权限", "Shared Folder & Permissions"),
                    footer: L10n.t(
                        "严格启用路径隔离沙盒，自动拦截 ../ 越级访问与指向目录外的软链接。",
                        "Strict directory jail is always enforced, blocking ../ traversal and out-of-root symlinks."
                    )
                ) {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 8) {
                            TextField(L10n.t("共享目录路径", "Shared folder path"), text: $viewModel.config.rootDirectory)
                                .textFieldStyle(RoundedBorderTextFieldStyle())
                                .disabled(viewModel.isEditingLocked)

                            Button(L10n.t("选择目录…", "Browse…")) {
                                viewModel.chooseDirectory()
                            }
                            .disabled(viewModel.isEditingLocked)

                            Button(L10n.t("访达打开", "Reveal")) {
                                viewModel.openSharedDirectoryInFinder()
                            }
                        }

                        if !viewModel.presets.isEmpty {
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 6) {
                                    Text(L10n.t("预设", "Presets"))
                                        .font(.caption)
                                        .foregroundColor(.secondary)

                                    ForEach(viewModel.presets) { preset in
                                        let isCurrent = preset.path == viewModel.config.rootDirectory && preset.permission == viewModel.config.permission
                                        HStack(spacing: 5) {
                                            Button(action: {
                                                viewModel.applyPreset(preset)
                                            }) {
                                                Text(preset.name)
                                                    .font(.caption)
                                                    .foregroundColor(isCurrent ? .accentColor : .primary)
                                            }
                                            .buttonStyle(PlainButtonStyle())
                                            .disabled(viewModel.isEditingLocked)

                                            if !viewModel.isEditingLocked {
                                                Button(action: {
                                                    viewModel.removePreset(id: preset.id)
                                                }) {
                                                    Image(systemName: "xmark.circle.fill")
                                                        .font(.system(size: 11))
                                                        .foregroundColor(Color.secondary.opacity(0.75))
                                                }
                                                .buttonStyle(PlainButtonStyle())
                                            }
                                        }
                                        .padding(.horizontal, 9)
                                        .padding(.vertical, 4)
                                        .background(
                                            Capsule()
                                                .fill(isCurrent ? Color.accentColor.opacity(0.14) : Color(NSColor.quaternaryLabelColor).opacity(0.32))
                                        )
                                    }
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)

                    HIGDivider()

                    HIGSettingRow(
                        title: L10n.t("访问权限", "Access Permission"),
                        subtitle: L10n.t("控制局域网客户端对共享目录的操作范围", "Controls allowed client operations inside the shared folder"),
                        icon: "hand.raised.fill",
                        iconColor: .orange
                    ) {
                        HStack(spacing: 8) {
                            Picker("", selection: $viewModel.config.permission) {
                                ForEach(AccessPermission.allCases) { perm in
                                    Text(perm.displayName).tag(perm)
                                }
                            }
                            .labelsHidden()
                            .frame(minWidth: 230, maxWidth: 320)
                            .disabled(viewModel.isEditingLocked)

                            Button(L10n.t("存为预设", "Save Preset")) {
                                viewModel.saveCurrentAsPreset()
                            }
                            .disabled(viewModel.isEditingLocked)
                        }
                    }
                }

                // FTP 协议卡片
                HIGSection(title: L10n.t("FTP 服务", "FTP Server")) {
                    HIGSettingRow(
                        title: L10n.t("启用 FTP", "Enable FTP"),
                        subtitle: L10n.t("支持 PASV / EPSV 多网卡自适应、UTF-8 与断点续传", "Supports multi-NIC PASV/EPSV, UTF-8, and resumable transfers"),
                        icon: "arrow.left.arrow.right.circle.fill",
                        iconColor: .blue
                    ) {
                        Toggle("", isOn: $viewModel.config.enableFTP)
                            .labelsHidden()
                            .disabled(viewModel.isEditingLocked)
                    }

                    HIGDivider(leadingInset: 52)

                    HIGSettingRow(
                        title: L10n.t("监听端口与被动端口段", "Port & Passive Port Range"),
                        subtitle: L10n.t("默认端口 21；被动数据通道使用指定高位端口段", "Default port 21; passive data channels use the high port range")
                    ) {
                        HStack(spacing: 6) {
                            TextField("21", text: $viewModel.ftpPortText)
                                .textFieldStyle(RoundedBorderTextFieldStyle())
                                .font(.system(size: 12, design: .monospaced))
                                .frame(width: 64)
                                .disabled(viewModel.isEditingLocked || !viewModel.config.enableFTP)

                            Text(L10n.t("被动", "PASV"))
                                .font(.caption)
                                .foregroundColor(.secondary)
                                .padding(.leading, 6)

                            TextField("50000", text: $viewModel.pasvStartText)
                                .textFieldStyle(RoundedBorderTextFieldStyle())
                                .font(.system(size: 12, design: .monospaced))
                                .frame(width: 64)
                                .disabled(viewModel.isEditingLocked || !viewModel.config.enableFTP)
                            Text("–")
                                .foregroundColor(.secondary)
                            TextField("50100", text: $viewModel.pasvEndText)
                                .textFieldStyle(RoundedBorderTextFieldStyle())
                                .font(.system(size: 12, design: .monospaced))
                                .frame(width: 64)
                                .disabled(viewModel.isEditingLocked || !viewModel.config.enableFTP)
                        }
                    }

                    HIGDivider(leadingInset: 52)

                    HIGSettingRow(
                        title: L10n.t("允许匿名登录", "Allow Anonymous Login"),
                        subtitle: L10n.t("允许客户端以 anonymous / ftp 免密接入", "Allows clients to sign in as anonymous / ftp without a password")
                    ) {
                        Toggle("", isOn: $viewModel.config.ftpAllowAnonymous)
                            .labelsHidden()
                            .disabled(viewModel.isEditingLocked || !viewModel.config.enableFTP)
                    }
                }

                // SFTP 协议卡片
                HIGSection(title: L10n.t("SFTP 服务", "SFTP Server")) {
                    HIGSettingRow(
                        title: L10n.t("启用 SFTP", "Enable SFTP"),
                        subtitle: L10n.t("SSHv2 Curve25519 · Ed25519 · AES-GCM/CTR 加密传输", "Encrypted SSHv2 transfer with Curve25519, Ed25519 & AES-GCM/CTR"),
                        icon: "lock.circle.fill",
                        iconColor: .green
                    ) {
                        Toggle("", isOn: $viewModel.config.enableSFTP)
                            .labelsHidden()
                            .disabled(viewModel.isEditingLocked)
                    }

                    HIGDivider(leadingInset: 52)

                    HIGSettingRow(
                        title: L10n.t("监听端口", "Listen Port"),
                        subtitle: L10n.t("默认端口 22（若与系统远程登录冲突，可改为 2222）", "Default port 22 (use 2222 if macOS Remote Login is enabled)")
                    ) {
                        TextField("22", text: $viewModel.sftpPortText)
                            .textFieldStyle(RoundedBorderTextFieldStyle())
                            .font(.system(size: 12, design: .monospaced))
                            .frame(width: 76)
                            .disabled(viewModel.isEditingLocked || !viewModel.config.enableSFTP)
                    }

                    HIGDivider(leadingInset: 52)

                    HIGSettingRow(
                        title: L10n.t("允许免密登录", "Allow No-Password Login"),
                        subtitle: L10n.t("支持 RFC 4252 none 认证，终端直接 sftp <IP> 免密直连", "Supports RFC 4252 none auth for passwordless sftp <IP> access")
                    ) {
                        Toggle("", isOn: $viewModel.config.sftpAllowAnonymous)
                            .labelsHidden()
                            .disabled(viewModel.isEditingLocked || !viewModel.config.enableSFTP)
                    }
                }

                // 安全与特权端口智能提醒横幅
                if ((viewModel.config.enableFTP && viewModel.config.ftpAllowAnonymous)
                    || (viewModel.config.enableSFTP && viewModel.config.sftpAllowAnonymous))
                    && viewModel.config.permission != .readOnly {
                    HIGBanner(
                        icon: "exclamationmark.triangle.fill",
                        tint: .red,
                        text: L10n.t(
                            "安全提醒：当前已开启匿名/免密登录且目录允许写入（\(viewModel.config.permission.shortName)），同网段任意设备均可免密写入。如仅需分发文件，建议将权限切换为「只读」。",
                            "Security Notice: Anonymous/no-password access is enabled with write permission (\(viewModel.config.permission.shortName)). Any device on your LAN can write files. Switch to Read-Only if you only need to share files."
                        )
                    )
                }

                if viewModel.needsPrivilegeForCurrentPorts {
                    HIGBanner(
                        icon: "lock.shield.fill",
                        tint: .orange,
                        text: L10n.t(
                            "当前包含 1024 以下默认端口，启动时将弹出一次系统管理员授权确认；文件服务本身仍以普通用户权限运行。改为 2121 / 2222 等高位端口可免授权直接启动。",
                            "Ports below 1024 require a one-time macOS administrator prompt on startup; the file server itself still runs as your standard user. Switch to ports like 2121 / 2222 to start without elevation."
                        )
                    )
                }
            }
            .padding(HIGTheme.pagePadding)
        }
    }

    // MARK: - 分区 3：安全与限速

    private var securityConfigPage: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                // 账号凭证
                HIGSection(title: L10n.t("账号与 SSH 密钥", "Credentials & SSH Keys")) {
                    HIGSettingRow(
                        title: L10n.t("用户名", "Username"),
                        icon: "person.fill",
                        iconColor: .blue
                    ) {
                        TextField("share", text: $viewModel.config.username)
                            .textFieldStyle(RoundedBorderTextFieldStyle())
                            .frame(width: 200)
                            .disabled(viewModel.isEditingLocked)
                    }

                    HIGDivider(leadingInset: 52)

                    HIGSettingRow(
                        title: L10n.t("密码", "Password"),
                        icon: "key.fill",
                        iconColor: .orange
                    ) {
                        HStack(spacing: 8) {
                            Group {
                                if showPassword {
                                    TextField(L10n.t("密码", "Password"), text: $viewModel.config.password)
                                } else {
                                    SecureField(L10n.t("密码", "Password"), text: $viewModel.config.password)
                                }
                            }
                            .textFieldStyle(RoundedBorderTextFieldStyle())
                            .frame(width: 170)
                            .disabled(viewModel.isEditingLocked)

                            Button(showPassword ? L10n.t("隐藏", "Hide") : L10n.t("显示", "Show")) {
                                showPassword.toggle()
                            }
                            Button(L10n.t("随机", "Random")) {
                                viewModel.regeneratePassword()
                            }
                            .disabled(viewModel.isEditingLocked)

                            Button(L10n.t("复制账密", "Copy")) {
                                let credsText = L10n.t(
                                    "用户名: \(viewModel.config.username)\n密码: \(viewModel.config.password)",
                                    "Username: \(viewModel.config.username)\nPassword: \(viewModel.config.password)"
                                )
                                viewModel.copyToClipboard(credsText, label: L10n.t("用户名与密码", "credentials"))
                            }
                        }
                    }

                    HIGDivider(leadingInset: 52)

                    HIGSettingRow(
                        title: L10n.t("授权 SSH 公钥", "Authorized SSH Public Keys"),
                        subtitle: L10n.t("支持 OpenSSH ssh-ed25519 公钥免密登录 SFTP", "Allow passwordless SFTP login via OpenSSH ssh-ed25519 keys"),
                        icon: "person.badge.key.fill",
                        iconColor: .green
                    ) {
                        Button(showPublicKeys ? L10n.t("收起", "Hide") : L10n.t("编辑公钥", "Configure")) {
                            showPublicKeys.toggle()
                        }
                    }

                    if showPublicKeys {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(L10n.t("每行粘贴一条 OpenSSH ssh-ed25519 公钥：", "Paste one OpenSSH ssh-ed25519 public key per line:"))
                                .font(.caption)
                                .foregroundColor(.secondary)
                            TextEditor(text: $viewModel.config.authorizedPublicKeys)
                                .font(.system(size: 11, design: .monospaced))
                                .frame(height: 82)
                                .padding(4)
                                .background(Color(NSColor.textBackgroundColor))
                                .cornerRadius(6)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 6)
                                        .stroke(HIGTheme.hairlineBorder, lineWidth: 0.75)
                                )
                                .disabled(viewModel.isEditingLocked)
                        }
                        .padding(.horizontal, 14)
                        .padding(.bottom, 12)
                    }
                }

                // 实时限速
                HIGSection(
                    title: L10n.t("带宽限速（实时热生效）", "Bandwidth Limits (Live)"),
                    footer: L10n.t(
                        "使用令牌桶平滑限速，服务运行期间也可随时调整，FTP 与 SFTP 统一生效。",
                        "Token-bucket throttling applies immediately to both FTP and SFTP, even while running."
                    )
                ) {
                    HIGSettingRow(
                        title: L10n.t("客户端下载限速", "Client Download Limit"),
                        subtitle: L10n.t("限制本机向外发送文件的最大带宽", "Limits outbound transfer speed from this Mac"),
                        icon: "arrow.up.circle.fill",
                        iconColor: .green
                    ) {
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
                        .frame(width: 140)
                    }

                    HIGDivider(leadingInset: 52)

                    HIGSettingRow(
                        title: L10n.t("客户端上传限速", "Client Upload Limit"),
                        subtitle: L10n.t("限制局域网设备向本机写入文件的最大带宽", "Limits inbound upload speed to this Mac"),
                        icon: "arrow.down.circle.fill",
                        iconColor: .purple
                    ) {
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
                        .frame(width: 140)
                    }
                }

                // 系统选项
                HIGSection(title: L10n.t("系统集成", "System Integration")) {
                    HIGSettingRow(
                        title: L10n.t("阻止系统自动休眠", "Prevent System Sleep"),
                        subtitle: L10n.t("服务运行期间保持唤醒，防止大文件传输中断", "Keeps Mac awake while running to avoid interrupting transfers"),
                        icon: "bolt.shield.fill",
                        iconColor: .yellow
                    ) {
                        Toggle("", isOn: $viewModel.config.preventSleep)
                            .labelsHidden()
                            .disabled(viewModel.isEditingLocked)
                    }

                    HIGDivider(leadingInset: 52)

                    HIGSettingRow(
                        title: L10n.t("启用 Bonjour 局域网广播", "Bonjour LAN Discovery"),
                        subtitle: L10n.t("通过 mDNS 广播服务，便于访达及局域网客户端自动发现", "Broadcasts via mDNS so Finder and LAN apps discover this Mac"),
                        icon: "dot.radiowaves.left.and.right",
                        iconColor: .blue
                    ) {
                        Toggle("", isOn: $viewModel.config.enableBonjour)
                            .labelsHidden()
                            .disabled(viewModel.isEditingLocked)
                    }
                }
            }
            .padding(HIGTheme.pagePadding)
        }
    }

    // MARK: - 分区 4：活跃连接

    private var activeClientsPage: some View {
        Group {
            if viewModel.snapshot.activeConnections.isEmpty {
                VStack(spacing: 12) {
                    Spacer()
                    ZStack {
                        Circle()
                            .fill(Color(NSColor.quaternaryLabelColor).opacity(0.28))
                            .frame(width: 64, height: 64)
                        Image(systemName: "cable.connector.horizontal")
                            .font(.system(size: 26, weight: .light))
                            .foregroundColor(.secondary)
                    }
                    Text(viewModel.status.isRunning ? L10n.t("暂无设备接入", "No Connected Clients") : L10n.t("服务器尚未启动", "Server Not Running"))
                        .font(.headline)
                        .foregroundColor(.primary)
                    Text(L10n.t("设备连入后，这里将实时显示来源 IP、当前传输文件和流量统计。", "Connected clients, active file transfers, and session traffic will appear here in real time."))
                        .font(.callout)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 380)
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        HIGSection(
                            title: L10n.plural(
                                viewModel.snapshot.activeConnections.count,
                                zh: "当前共 \(viewModel.snapshot.activeConnections.count) 台已连接设备",
                                enSingular: "1 Connected Device",
                                enPlural: "\(viewModel.snapshot.activeConnections.count) Connected Devices"
                            )
                        ) {
                            ForEach(Array(viewModel.snapshot.activeConnections.enumerated()), id: \.element.id) { index, conn in
                                if index > 0 {
                                    HIGDivider(leadingInset: 14)
                                }
                                HStack(spacing: 12) {
                                    HIGStatusBadge(
                                        text: conn.protocolType.rawValue,
                                        color: conn.protocolType == .ftp ? .blue : .green,
                                        showDot: false
                                    )
                                    .frame(width: 50, alignment: .leading)

                                    VStack(alignment: .leading, spacing: 3) {
                                        HStack(spacing: 8) {
                                            Text(conn.remoteAddress)
                                                .font(.system(size: 13, weight: .semibold, design: .monospaced))
                                            Text(L10n.t("用户：\(conn.username)", "User: \(conn.username)"))
                                                .font(.caption)
                                                .foregroundColor(.secondary)
                                        }
                                        if let file = conn.currentFile {
                                            HStack(spacing: 4) {
                                                Image(systemName: "arrow.triangle.2.circlepath")
                                                    .font(.system(size: 10))
                                                    .foregroundColor(.accentColor)
                                                Text(L10n.t("正在传输：\(file)", "Transferring: \(file)"))
                                                    .font(.caption)
                                                    .foregroundColor(.accentColor)
                                                    .lineLimit(1)
                                            }
                                        } else {
                                            Text(L10n.t("空闲已连接", "Connected (Idle)"))
                                                .font(.caption)
                                                .foregroundColor(.secondary)
                                        }
                                    }

                                    Spacer()

                                    VStack(alignment: .trailing, spacing: 2) {
                                        Text("\(L10n.t("下载", "Down")) \(ByteFormatting.formatBytes(conn.bytesSent))")
                                            .font(.system(size: 11, design: .monospaced))
                                        Text("\(L10n.t("上传", "Up")) \(ByteFormatting.formatBytes(conn.bytesReceived))")
                                            .font(.system(size: 11, design: .monospaced))
                                            .foregroundColor(.secondary)
                                    }

                                    Button(L10n.t("断开", "Disconnect")) {
                                        viewModel.kickConnection(id: conn.id)
                                    }
                                }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 11)
                            }
                        }
                    }
                    .padding(HIGTheme.pagePadding)
                }
            }
        }
    }

    // MARK: - 分区 5：运行日志

    private var filteredLogs: [LogEntry] {
        switch logFilter {
        case .all:
            return viewModel.logs
        case .issuesOnly:
            return viewModel.logs.filter { $0.level != .info }
        }
    }

    private var logsPage: some View {
        let entries = filteredLogs
        return VStack(spacing: 0) {
            HStack(spacing: 12) {
                Picker("", selection: $logFilter) {
                    Text(L10n.t("全部", "All")).tag(LogFilterMode.all)
                    Text(L10n.t("警告与错误", "Warnings & Errors")).tag(LogFilterMode.issuesOnly)
                }
                .pickerStyle(SegmentedPickerStyle())
                .frame(width: 210)

                Text(
                    L10n.plural(
                        entries.count,
                        zh: "共 \(entries.count) 条（最多保留 500 条）",
                        enSingular: "1 entry (max 500)",
                        enPlural: "\(entries.count) entries (max 500)"
                    )
                )
                .font(.caption)
                .foregroundColor(.secondary)

                Spacer()

                Button(L10n.t("复制全部", "Copy All")) {
                    let all = entries.map { formatLogLine($0) }.joined(separator: "\n")
                    viewModel.copyToClipboard(all, label: L10n.t("全部日志", "all logs"))
                }
                .disabled(entries.isEmpty)

                Button(L10n.t("清空", "Clear")) {
                    viewModel.clearLogs()
                }
                .disabled(viewModel.logs.isEmpty)
            }
            .padding(.horizontal, HIGTheme.pagePadding)
            .padding(.vertical, 10)
            .background(Color(NSColor.controlBackgroundColor).opacity(0.45))

            Divider()

            if entries.isEmpty {
                VStack(spacing: 10) {
                    Spacer()
                    Image(systemName: "doc.text")
                        .font(.system(size: 28, weight: .light))
                        .foregroundColor(.secondary)
                    Text(L10n.t("暂无日志记录", "No Log Entries"))
                        .font(.headline)
                        .foregroundColor(.secondary)
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(entries.indices.reversed(), id: \.self) { idx in
                            let entry = entries[idx]
                            HStack(alignment: .top, spacing: 8) {
                                Circle()
                                    .fill(logColor(entry.level))
                                    .frame(width: 6, height: 6)
                                    .padding(.top, 4)
                                Text(Self.logTimeFormatter.string(from: entry.timestamp))
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundColor(.secondary)
                                Text("[\(entry.source)]")
                                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                    .foregroundColor(logColor(entry.level))
                                    .frame(width: 72, alignment: .leading)
                                Text(entry.message)
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundColor(entry.level == .error ? .red : .primary)
                                    .fixedSize(horizontal: false, vertical: true)
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, HIGTheme.pagePadding)
                            .padding(.vertical, 6)
                            .background(idx % 2 == 0 ? Color.clear : Color(NSColor.quaternaryLabelColor).opacity(0.12))
                        }
                    }
                    .padding(.vertical, 6)
                }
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

    // MARK: - 原生二维码 Sheet & 毛玻璃 HUD Toast

    private func qrSheet(_ target: QRPopoverTarget) -> some View {
        VStack(spacing: 14) {
            HIGStatusBadge(
                text: target.protocolName,
                color: target.protocolName == "FTP" ? .blue : .green,
                showDot: false
            )

            Text(target.title)
                .font(.headline)

            QRCodeImageView(content: target.payload, size: 204)
                .padding(12)
                .background(Color.white)
                .cornerRadius(12)
                .overlay(
                    RoundedRectangle(cornerRadius: 12)
                        .stroke(HIGTheme.hairlineBorder, lineWidth: 0.75)
                )
                .shadow(color: Color.black.opacity(0.08), radius: 8, x: 0, y: 3)

            Text(target.displayURL)
                .font(.system(size: 12, design: .monospaced))
                .foregroundColor(.primary)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Color(NSColor.controlBackgroundColor))
                .cornerRadius(6)

            Text(L10n.t("二维码已包含当前账号密码，便于手机/平板客户端扫码直连。", "This QR code includes your current credentials for quick mobile/tablet connection."))
                .font(.caption)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)

            Divider()

            HStack(spacing: 10) {
                Button(L10n.t("复制含密链接", "Copy URL with Credentials")) {
                    viewModel.copyToClipboard(target.payload, label: L10n.t("含密连接地址", "URL with credentials"))
                }
                Spacer()
                Button(L10n.t("完成", "Done")) {
                    qrTarget = nil
                }
            }
        }
        .padding(22)
        .frame(width: 360)
    }

    private var toastOverlay: some View {
        Group {
            if let msg = viewModel.toastMessage {
                HIGToastHUD(message: msg)
                    .padding(.bottom, 18)
                    .transition(AnyTransition.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.18), value: viewModel.toastMessage)
    }
}
