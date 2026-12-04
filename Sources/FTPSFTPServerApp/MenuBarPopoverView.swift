import SwiftUI
import AppKit
import ServerCore

public struct MenuBarPopoverView: View {
    @ObservedObject var viewModel: AppViewModel

    public init(viewModel: AppViewModel) {
        self.viewModel = viewModel
    }

    public var body: some View {
        let _ = viewModel.appLanguage
        return VStack(alignment: .leading, spacing: 12) {
            // 顶部状态 + 启停按钮
            HStack {
                HStack(spacing: 6) {
                    Circle()
                        .fill(statusColor)
                        .frame(width: 9, height: 9)
                    Text(
                        viewModel.status.isRunning
                            ? L10n.t("服务运行中", "Server Running")
                            : (viewModel.status == .starting ? L10n.t("启动中...", "Starting...") : L10n.t("服务已停止", "Server Stopped"))
                    )
                    .font(.system(size: 13, weight: .semibold))
                }
                Spacer()
                Button(action: {
                    viewModel.toggleServer()
                }) {
                    Text(viewModel.status.isRunning ? L10n.t("停止", "Stop") : L10n.t("启动", "Start"))
                        .font(.system(size: 12, weight: .medium))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(viewModel.status.isRunning ? Color.orange : Color.accentColor)
                        .foregroundColor(.white)
                        .cornerRadius(5)
                }
                .buttonStyle(PlainButtonStyle())
                .disabled(viewModel.status == .starting)
            }

            Divider()

            // 实时指标
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.t("连接数", "Clients"))
                        .font(.system(size: 10))
                        .foregroundColor(.secondary)
                    Text("\(viewModel.snapshot.activeConnections.count)")
                        .font(.system(size: 14, weight: .semibold, design: .monospaced))
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    Text("\(L10n.t("下载", "Down")) ↑ \(ByteFormatting.formatSpeed(viewModel.snapshot.downloadSpeedBps))")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundColor(.green)
                    Text("\(L10n.t("上传", "Up")) ↓ \(ByteFormatting.formatSpeed(viewModel.snapshot.uploadSpeedBps))")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundColor(.purple)
                }
            }

            // 目录与权限摘要
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(L10n.t("共享目录", "Shared Folder"))
                        .font(.system(size: 10))
                        .foregroundColor(.secondary)
                    Spacer()
                    Text(viewModel.config.permission.shortName)
                        .font(.system(size: 10, weight: .medium))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Color.secondary.opacity(0.15))
                        .cornerRadius(3)
                }
                Text(viewModel.config.rootDirectory)
                    .font(.system(size: 11))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Divider()

            // 多网卡选择与一键复制
            VStack(alignment: .leading, spacing: 6) {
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
                    HStack {
                        Text(viewModel.ftpAddress(ip: ip))
                            .font(.system(size: 11, design: .monospaced))
                            .lineLimit(1)
                        Spacer()
                        Button(L10n.t("复制", "Copy")) {
                            viewModel.copyToClipboard(viewModel.ftpAddress(ip: ip), label: L10n.t("FTP 地址", "FTP URL"))
                        }
                        .font(.system(size: 11))
                    }
                }

                if viewModel.config.enableSFTP {
                    HStack {
                        Text(viewModel.sftpAddress(ip: ip))
                            .font(.system(size: 11, design: .monospaced))
                            .lineLimit(1)
                        Spacer()
                        Button(L10n.t("复制", "Copy")) {
                            viewModel.copyToClipboard(viewModel.sftpAddress(ip: ip), label: L10n.t("SFTP 地址", "SFTP URL"))
                        }
                        .font(.system(size: 11))
                    }
                }
            }

            if let toast = viewModel.toastMessage {
                Text(toast)
                    .font(.system(size: 11))
                    .foregroundColor(.accentColor)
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
        .frame(width: 326)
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
