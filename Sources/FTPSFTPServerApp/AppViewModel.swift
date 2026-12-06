import Foundation
import AppKit
import Combine
import ServerCore

public final class AppViewModel: ObservableObject {
    public let coordinator = ServerCoordinator()

    @Published public var config: ServerConfig
    @Published public var presets: [DirectoryPreset]
    @Published public var status: ServiceStatus = .stopped
    @Published public var interfaces: [NetworkInterfaceInfo] = []
    @Published public var selectedDisplayIP: String = "127.0.0.1"
    @Published public var snapshot: TrafficSnapshot = .empty
    @Published public var downloadHistory: [Double] = Array(repeating: 0, count: 60)
    @Published public var uploadHistory: [Double] = Array(repeating: 0, count: 60)
    @Published public var logs: [LogEntry] = []
    @Published public var issueLogCount: Int = 0
    @Published public var toastMessage: String? = nil
    @Published public var boundInterfaceOfflineWarning: String? = nil
    @Published public var appLanguage: AppLanguage = L10n.preference

    // 端口文本绑定（避免输入过程中数字解析抖动）
    @Published public var ftpPortText: String
    @Published public var sftpPortText: String
    @Published public var pasvStartText: String
    @Published public var pasvEndText: String

    public var onMenuBarNeedsUpdate: ((ServiceStatus, TrafficSnapshot) -> Void)?
    public var onOpenMainWindow: (() -> Void)?
    public var onBeforeModalAlert: (() -> Void)?
    public var onLanguageChanged: (() -> Void)?

    private var metricsTimer: Timer?
    private var toastWorkItem: DispatchWorkItem?
    private var cancellables = Set<AnyCancellable>()

    public init() {
        let loaded = ServerCoordinator.loadSavedConfig()
        self.config = loaded
        self.presets = ServerCoordinator.loadSavedPresets()
        self.ftpPortText = String(loaded.ftpPort)
        self.sftpPortText = String(loaded.sftpPort)
        self.pasvStartText = String(loaded.ftpPassivePortStart)
        self.pasvEndText = String(loaded.ftpPassivePortEnd)

        coordinator.onStatusChanged = { [weak self] newStatus in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.status = newStatus
                if newStatus.isRunning {
                    self.downloadHistory = Array(repeating: 0, count: 60)
                    self.uploadHistory = Array(repeating: 0, count: 60)
                    self.startMetricsTimer()
                    self.evaluateBoundInterfaceHealth()
                } else {
                    self.stopMetricsTimer()
                    self.snapshot = .empty
                    self.boundInterfaceOfflineWarning = nil
                }
                self.onMenuBarNeedsUpdate?(newStatus, self.snapshot)
            }
        }

        coordinator.onLogAppended = { [weak self] entry in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.logs.append(entry)
                if entry.level != .info {
                    self.issueLogCount += 1
                }
                if self.logs.count > 500 {
                    let overflow = self.logs.count - 500
                    let removedIssues = self.logs.prefix(overflow).filter { $0.level != .info }.count
                    self.logs.removeFirst(overflow)
                    self.issueLogCount = max(0, self.issueLogCount - removedIssues)
                }
            }
        }

        coordinator.networkMonitor.startMonitoring { [weak self] list in
            DispatchQueue.main.async {
                self?.applyInterfaces(list)
            }
        }

        // 配置或端口输入变动后自动防抖持久化，避免未点击“启动”直接退出时丢失设置
        $config
            .dropFirst()
            .debounce(for: .milliseconds(400), scheduler: RunLoop.main)
            .sink { [weak self] _ in
                self?.persistCurrentConfigSilently()
            }
            .store(in: &cancellables)

        Publishers.MergeMany([
            $ftpPortText.dropFirst().eraseToAnyPublisher(),
            $sftpPortText.dropFirst().eraseToAnyPublisher(),
            $pasvStartText.dropFirst().eraseToAnyPublisher(),
            $pasvEndText.dropFirst().eraseToAnyPublisher()
        ])
        .debounce(for: .milliseconds(500), scheduler: RunLoop.main)
        .sink { [weak self] _ in
            self?.persistCurrentConfigSilently()
        }
        .store(in: &cancellables)
    }

    public func persistCurrentConfigSilently() {
        var toSave = config
        if let p = UInt16(ftpPortText.trimmingCharacters(in: .whitespaces)), p >= 1 {
            toSave.ftpPort = p
        }
        if let p = UInt16(sftpPortText.trimmingCharacters(in: .whitespaces)), p >= 1 {
            toSave.sftpPort = p
        }
        if let ps = UInt16(pasvStartText.trimmingCharacters(in: .whitespaces)),
           let pe = UInt16(pasvEndText.trimmingCharacters(in: .whitespaces)),
           ps >= 1024, pe >= 1024 {
            toSave.ftpPassivePortStart = min(ps, pe)
            toSave.ftpPassivePortEnd = max(ps, pe)
        }
        ServerCoordinator.saveConfig(toSave)
    }

    private func startMetricsTimer() {
        stopMetricsTimer()
        metricsTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            guard let self = self, self.status.isRunning else { return }
            let snap = self.coordinator.tracker.sampleSnapshot()
            self.snapshot = snap
            self.downloadHistory.append(snap.downloadSpeedBps)
            if self.downloadHistory.count > 60 {
                self.downloadHistory.removeFirst(self.downloadHistory.count - 60)
            }
            self.uploadHistory.append(snap.uploadSpeedBps)
            if self.uploadHistory.count > 60 {
                self.uploadHistory.removeFirst(self.uploadHistory.count - 60)
            }
            self.onMenuBarNeedsUpdate?(self.status, snap)
        }
    }

    private func stopMetricsTimer() {
        metricsTimer?.invalidate()
        metricsTimer = nil
    }

    deinit {
        metricsTimer?.invalidate()
        coordinator.networkMonitor.stopMonitoring()
    }

    private func applyInterfaces(_ list: [NetworkInterfaceInfo]) {
        interfaces = list
        evaluateBoundInterfaceHealth()
        if config.bindAddress != "0.0.0.0" {
            // 若已绑定单个网卡且该网卡仍然存在，则展示该网卡 IP
            if list.contains(where: { $0.ipAddress == config.bindAddress }) {
                selectedDisplayIP = config.bindAddress
                return
            }
        }
        if !list.contains(where: { $0.ipAddress == selectedDisplayIP }) {
            selectedDisplayIP = list.first?.ipAddress ?? "127.0.0.1"
        }
    }

    public func setLanguage(_ language: AppLanguage) {
        L10n.setPreference(language)
        appLanguage = language
        // 重新刷新网卡显示名与单网卡离线告警，使当前展示内容立刻切换为目标语言
        interfaces = NetworkInterfaceMonitor.enumerateInterfaces()
        evaluateBoundInterfaceHealth()
        onLanguageChanged?()
        showToast(L10n.t("语言已切换为 \(language.menuDisplayName)", "Language switched to \(language.menuDisplayName)"))
    }

    private func evaluateBoundInterfaceHealth() {
        guard status.isRunning,
              let activeBind = coordinator.currentActiveConfig()?.bindAddress,
              activeBind != "0.0.0.0" else {
            boundInterfaceOfflineWarning = nil
            return
        }
        let stillAlive = interfaces.contains { $0.ipAddress == activeBind }
        if !stillAlive {
            let msg = L10n.t(
                "已绑定的单网卡地址 \(activeBind) 当前已离线或 IP 已变更，外部设备可能无法连入；请停止服务后重新选择网卡。",
                "Bound interface \(activeBind) is offline or its IP changed. External devices may not connect; stop the server and select another interface."
            )
            if boundInterfaceOfflineWarning == nil {
                coordinator.appendLog(.warning, source: L10n.t("网络", "Network"), message: msg)
            }
            boundInterfaceOfflineWarning = msg
        } else {
            boundInterfaceOfflineWarning = nil
        }
    }

    public func handleSystemWake() {
        coordinator.appendLog(
            .info,
            source: L10n.t("系统", "System"),
            message: L10n.t("检测到系统从休眠唤醒，正在刷新本机网卡与局域网广播状态", "System woke from sleep; refreshing network interfaces and Bonjour broadcast")
        )
        applyInterfaces(NetworkInterfaceMonitor.enumerateInterfaces())
        coordinator.republishBonjourIfRunning()
    }

    public func refreshInterfaces() {
        applyInterfaces(NetworkInterfaceMonitor.enumerateInterfaces())
        showToast(L10n.t("已刷新本机网卡列表", "Network interfaces refreshed"))
    }

    /// 根据当前绑定模式返回应展示接入地址的网卡列表
    public var displayInterfaces: [NetworkInterfaceInfo] {
        if config.bindAddress == "0.0.0.0" {
            if interfaces.isEmpty {
                return [NetworkInterfaceInfo(bsdName: "lo0", displayName: L10n.t("本机回环", "Loopback"), ipAddress: "127.0.0.1")]
            }
            return interfaces
        } else {
            if let matched = interfaces.first(where: { $0.ipAddress == config.bindAddress }) {
                return [matched]
            }
            return [NetworkInterfaceInfo(bsdName: "custom", displayName: L10n.t("指定地址", "Custom Address"), ipAddress: config.bindAddress)]
        }
    }

    public var isEditingLocked: Bool {
        status == .starting || status.isRunning
    }

    public var needsPrivilegeForCurrentPorts: Bool {
        (config.enableFTP && parsedPort(ftpPortText, fallback: config.ftpPort) < 1024)
            || (config.enableSFTP && parsedPort(sftpPortText, fallback: config.sftpPort) < 1024)
    }

    // MARK: - 配置同步与目录选择

    private func parsedPort(_ text: String, fallback: UInt16) -> UInt16 {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let val = UInt16(trimmed), val >= 1 {
            return val
        }
        return fallback
    }

    public func syncPortInputsToConfig() -> Bool {
        if config.enableFTP {
            guard let p = UInt16(ftpPortText.trimmingCharacters(in: .whitespaces)), p >= 1 else {
                status = .error(L10n.t("FTP 端口无效，请输入 1-65535 之间的数字。", "Invalid FTP port. Please enter a number between 1 and 65535."))
                return false
            }
            config.ftpPort = p
            let ps = UInt16(pasvStartText.trimmingCharacters(in: .whitespaces)) ?? 50000
            let pe = UInt16(pasvEndText.trimmingCharacters(in: .whitespaces)) ?? 50100
            config.ftpPassivePortStart = max(1024, min(ps, pe))
            config.ftpPassivePortEnd = max(config.ftpPassivePortStart, pe)
            pasvStartText = String(config.ftpPassivePortStart)
            pasvEndText = String(config.ftpPassivePortEnd)
        }
        if config.enableSFTP {
            guard let p = UInt16(sftpPortText.trimmingCharacters(in: .whitespaces)), p >= 1 else {
                status = .error(L10n.t("SFTP 端口无效，请输入 1-65535 之间的数字。", "Invalid SFTP port. Please enter a number between 1 and 65535."))
                return false
            }
            config.sftpPort = p
        }
        return true
    }

    public func chooseDirectory() {
        guard !isEditingLocked else { return }
        let panel = NSOpenPanel()
        panel.title = L10n.t("选择要共享的目录", "Choose Shared Folder")
        panel.prompt = L10n.t("选择目录", "Choose")
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true

        let expanded = (config.rootDirectory as NSString).expandingTildeInPath
        let currentURL = URL(fileURLWithPath: expanded, isDirectory: true)
        if FileManager.default.fileExists(atPath: currentURL.path) {
            panel.directoryURL = currentURL
        }

        if panel.runModal() == .OK, let url = panel.url {
            config.rootDirectory = url.path
            ServerCoordinator.saveConfig(config)
        }
    }

    public func openSharedDirectoryInFinder() {
        let expanded = (config.rootDirectory as NSString).expandingTildeInPath
        NSWorkspace.shared.open(URL(fileURLWithPath: expanded, isDirectory: true))
    }

    public func regeneratePassword() {
        guard !isEditingLocked else { return }
        config.password = ServerConfig.generateRandomPassword(length: 8)
        ServerCoordinator.saveConfig(config)
        showToast(L10n.t("已生成新随机密码", "Generated new random password"))
    }

    // MARK: - 常用目录预设 & 运行中实时限速

    public func applyPreset(_ preset: DirectoryPreset) {
        guard !isEditingLocked else { return }
        config.rootDirectory = preset.path
        config.permission = preset.permission
        ServerCoordinator.saveConfig(config)
        showToast(L10n.t("已切换预设：\(preset.name)", "Applied preset: \(preset.name)"))
    }

    public func saveCurrentAsPreset() {
        let expanded = (config.rootDirectory as NSString).expandingTildeInPath
        let folderName = URL(fileURLWithPath: expanded).lastPathComponent
        let baseName = folderName.isEmpty ? L10n.t("根目录", "Root") : folderName
        let label = L10n.t("\(baseName)（\(config.permission.shortName)）", "\(baseName) (\(config.permission.shortName))")
        if let idx = presets.firstIndex(where: { $0.path == config.rootDirectory && $0.permission == config.permission }) {
            presets[idx].name = label
        } else {
            presets.append(DirectoryPreset(name: label, path: config.rootDirectory, permission: config.permission))
        }
        ServerCoordinator.savePresets(presets)
        showToast(L10n.t("已保存常用预设：\(label)", "Saved preset: \(label)"))
    }

    public func removePreset(id: UUID) {
        presets.removeAll { $0.id == id }
        ServerCoordinator.savePresets(presets)
    }

    public func applyLiveSpeedLimits() {
        coordinator.updateSpeedLimits(
            downloadMBps: config.maxDownloadSpeedMBps,
            uploadMBps: config.maxUploadSpeedMBps
        )
        ServerCoordinator.saveConfig(config)
        let dText = config.maxDownloadSpeedMBps > 0 ? String(format: "%.0f MB/s", config.maxDownloadSpeedMBps) : L10n.t("不限", "Unlimited")
        let uText = config.maxUploadSpeedMBps > 0 ? String(format: "%.0f MB/s", config.maxUploadSpeedMBps) : L10n.t("不限", "Unlimited")
        showToast(L10n.t("限速已更新：下载 \(dText) / 上传 \(uText)", "Speed limits updated: Download \(dText) / Upload \(uText)"))
    }

    // MARK: - 启停与退出

    public func startServer() {
        guard syncPortInputsToConfig() else { return }
        if config.bindAddress != "0.0.0.0" {
            selectedDisplayIP = config.bindAddress
        } else if !displayInterfaces.contains(where: { $0.ipAddress == selectedDisplayIP }) {
            selectedDisplayIP = displayInterfaces.first?.ipAddress ?? "127.0.0.1"
        }
        coordinator.start(config: config)
    }

    public func requestStopServer() {
        let active = coordinator.tracker.activeCount()
        if active > 0 {
            onBeforeModalAlert?()
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = L10n.plural(
                active,
                zh: "当前仍有 \(active) 个活跃连接",
                enSingular: "1 Active Connection Remaining",
                enPlural: "\(active) Active Connections Remaining"
            )
            alert.informativeText = L10n.t(
                "停止服务器将立即中断所有正在进行的下载或上传任务，确定要停止吗？",
                "Stopping the server will immediately interrupt all active downloads and uploads. Are you sure you want to stop?"
            )
            alert.addButton(withTitle: L10n.t("强制停止", "Force Stop"))
            alert.addButton(withTitle: L10n.t("取消", "Cancel"))
            if alert.runModal() != .alertFirstButtonReturn {
                return
            }
        }
        coordinator.stop()
        snapshot = .empty
    }

    public func toggleServer() {
        if status.isRunning {
            requestStopServer()
        } else if status != .starting {
            startServer()
        }
    }

    public func shouldConfirmBeforeQuit() -> Bool {
        return status.isRunning && coordinator.tracker.activeCount() > 0
    }

    public func requestQuitApp() {
        // 统一走 NSApp.terminate -> AppDelegate.applicationShouldTerminate，确保所有退出入口逻辑一致
        NSApp.terminate(nil)
    }

    public func kickConnection(id: UUID) {
        coordinator.tracker.disconnect(id: id)
        showToast(L10n.t("已断开该设备连接", "Disconnected client"))
    }

    public func clearLogs() {
        coordinator.clearLogs()
        logs.removeAll()
        issueLogCount = 0
    }

    // MARK: - 接入地址构造与剪贴板（实时跟随端口输入框变化并做标准 URL 编码）

    private var effectiveFTPPort: UInt16 {
        parsedPort(ftpPortText, fallback: config.ftpPort)
    }

    private var effectiveSFTPPort: UInt16 {
        parsedPort(sftpPortText, fallback: config.sftpPort)
    }

    public func ftpAddress(ip: String) -> String {
        ConnectionURLBuilder.ftpAddress(
            ip: ip,
            port: effectiveFTPPort,
            username: config.username,
            allowAnonymous: config.ftpAllowAnonymous
        )
    }

    public func sftpAddress(ip: String) -> String {
        ConnectionURLBuilder.sftpAddress(
            ip: ip,
            port: effectiveSFTPPort,
            username: config.username,
            allowAnonymous: config.sftpAllowAnonymous
        )
    }

    public func sftpCommand(ip: String) -> String {
        ConnectionURLBuilder.sftpCommand(
            ip: ip,
            port: effectiveSFTPPort,
            username: config.username,
            allowAnonymous: config.sftpAllowAnonymous
        )
    }

    public func qrPayload(ip: String, proto: ServerProtocol) -> String {
        let port = (proto == .ftp) ? effectiveFTPPort : effectiveSFTPPort
        let anon = (proto == .ftp) ? config.ftpAllowAnonymous : config.sftpAllowAnonymous
        return ConnectionURLBuilder.qrPayload(
            ip: ip,
            port: port,
            proto: proto,
            username: config.username,
            password: config.password,
            allowAnonymous: anon
        )
    }

    public func copyToClipboard(_ text: String, label: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
        showToast(L10n.t("已复制\(label)", "Copied \(label)"))
    }

    public func showToast(_ message: String) {
        toastWorkItem?.cancel()
        toastMessage = message
        let item = DispatchWorkItem { [weak self] in
            self?.toastMessage = nil
        }
        toastWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.2, execute: item)
    }
}
