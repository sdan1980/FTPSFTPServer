import SwiftUI
import AppKit
import ServerCore

/// macOS Control Center 风格菜单栏快速控制弹窗
public struct MenuBarPopoverView: View {
    @ObservedObject var viewModel: AppViewModel

    public init(viewModel: AppViewModel) {
        self.viewModel = viewModel
    }

    public var body: some View {
        let _ = viewModel.appLanguage
        return VStack(alignment: .leading, spacing: 12) {
            // 顶部控制头（状态 + 启停主按钮）
            HStack(spacing: 10) {
                ZStack {
                    Circle()
                        .fill(statusColor.opacity(0.16))
                        .frame(width: 30, height: 30)
                    Image(systemName: viewModel.status.isRunning ? "externaldrive.connected.to.line.below.fill" : "externaldrive.connected.to.line.below")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(statusColor)
                }

                VStack(alignment: .leading, spacing: 1) {
                    Text("FTP & SFTP Server")
                        .font(.system(size: 13, weight: .semibold))
                    Text(
                        viewModel.status.isRunning
                            ? L10n.t("运行中 · \(viewModel.snapshot.activeConnections.count) 台设备", "Running · \(viewModel.snapshot.activeConnections.count) client(s)")
                            : (viewModel.status == .starting ? L10n.t("正在启动…", "Starting…") : L10n.t("服务已停止", "Server Stopped"))
                    )
                    .font(.caption)
                    .foregroundColor(.secondary)
                }

                Spacer()

                HIGPrimaryButton(
                    title: viewModel.status.isRunning ? L10n.t("停止", "Stop") : L10n.t("启动", "Start"),
                    icon: viewModel.status.isRunning ? "stop.fill" : "play.fill",
                    tint: viewModel.status.isRunning ? .orange : .accentColor,
                    isLoading: viewModel.status == .starting,
                    isDisabled: viewModel.status == .starting
                ) {
                    viewModel.toggleServer()
                }
            }

            // 双列速率胶囊模块
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.up.circle.fill")
                            .font(.system(size: 10))
                            .foregroundColor(.green)
                        Text(L10n.t("下载", "Download"))
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    }
                    Text(ByteFormatting.formatSpeed(viewModel.snapshot.downloadSpeedBps))
                        .font(.system(size: 12, weight: .semibold, design: .monospaced))
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(HIGTheme.cardBackground)
                .cornerRadius(8)
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(HIGTheme.hairlineBorder, lineWidth: 0.75)
                )

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.down.circle.fill")
                            .font(.system(size: 10))
                            .foregroundColor(.purple)
                        Text(L10n.t("上传", "Upload"))
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    }
                    Text(ByteFormatting.formatSpeed(viewModel.snapshot.uploadSpeedBps))
                        .font(.system(size: 12, weight: .semibold, design: .monospaced))
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(HIGTheme.cardBackground)
                .cornerRadius(8)
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(HIGTheme.hairlineBorder, lineWidth: 0.75)
                )
            }

            // 共享目录与权限卡片
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Image(systemName: "folder.fill")
                        .font(.system(size: 11))
                        .foregroundColor(.accentColor)
                    Text(L10n.t("共享目录", "Shared Folder"))
                        .font(.caption)
                        .foregroundColor(.secondary)
                    Spacer()
                    HIGStatusBadge(text: viewModel.config.permission.shortName, color: .orange, showDot: false)
                }
                Text(viewModel.config.rootDirectory)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .padding(10)
            .background(HIGTheme.cardBackground)
            .cornerRadius(8)
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .stroke(HIGTheme.hairlineBorder, lineWidth: 0.75)
            )

            // 快速连接地址卡片
            VStack(alignment: .leading, spacing: 8) {
                if viewModel.displayInterfaces.count > 1 {
                    Picker(L10n.t("网卡", "Interface"), selection: $viewModel.selectedDisplayIP) {
                        ForEach(viewModel.displayInterfaces) { iface in
                            Text("\(iface.displayName) (\(iface.ipAddress))").tag(iface.ipAddress)
                        }
                    }
                    .labelsHidden()
                }

                let ip = viewModel.displayInterfaces.contains(where: { $0.ipAddress == viewModel.selectedDisplayIP })
                    ? viewModel.selectedDisplayIP
                    : (viewModel.displayInterfaces.first?.ipAddress ?? "127.0.0.1")

                if viewModel.config.enableFTP {
                    HStack(spacing: 6) {
                        HIGStatusBadge(text: "FTP", color: .blue, showDot: false)
                        Text(viewModel.ftpAddress(ip: ip))
                            .font(.system(size: 11, design: .monospaced))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer()
                        Button(L10n.t("复制", "Copy")) {
                            viewModel.copyToClipboard(viewModel.ftpAddress(ip: ip), label: L10n.t("FTP 地址", "FTP URL"))
                        }
                        .font(.caption)
                    }
                }

                if viewModel.config.enableFTP && viewModel.config.enableSFTP {
                    Divider()
                }

                if viewModel.config.enableSFTP {
                    HStack(spacing: 6) {
                        HIGStatusBadge(text: "SFTP", color: .green, showDot: false)
                        Text(viewModel.sftpAddress(ip: ip))
                            .font(.system(size: 11, design: .monospaced))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer()
                        Button(L10n.t("复制", "Copy")) {
                            viewModel.copyToClipboard(viewModel.sftpAddress(ip: ip), label: L10n.t("SFTP 地址", "SFTP URL"))
                        }
                        .font(.caption)
                    }
                }
            }
            .padding(10)
            .background(HIGTheme.cardBackground)
            .cornerRadius(8)
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .stroke(HIGTheme.hairlineBorder, lineWidth: 0.75)
            )

            if let toast = viewModel.toastMessage {
                HStack(spacing: 5) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 11))
                        .foregroundColor(.accentColor)
                    Text(toast)
                        .font(.caption)
                        .foregroundColor(.accentColor)
                }
                .padding(.horizontal, 4)
            }

            Divider()

            HStack {
                Button(L10n.t("打开主窗口", "Open Dashboard")) {
                    viewModel.onOpenMainWindow?()
                }
                Spacer()
                Button(L10n.t("退出应用", "Quit")) {
                    viewModel.requestQuitApp()
                }
            }
        }
        .padding(14)
        .frame(width: 344)
    }

    private var statusColor: Color {
        switch viewModel.status {
        case .running: return .green
        case .starting: return .orange
        case .stopped: return .gray
        case .error: return .red
        }
    }
}
