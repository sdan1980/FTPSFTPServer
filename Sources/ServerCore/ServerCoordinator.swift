import Foundation

public final class ServerCoordinator {
    private static let configDefaultsKey = "com.ftpsftpserver.config.v1"
    private static let presetsDefaultsKey = "com.ftpsftpserver.presets.v1"

    public let tracker = TrafficTracker()
    public let networkMonitor = NetworkInterfaceMonitor()
    public let downloadLimiter = BandwidthLimiter(bytesPerSecond: 0)
    public let uploadLimiter = BandwidthLimiter(bytesPerSecond: 0)
    private let bonjour = BonjourBroadcaster()
    private let sleepPreventer = SleepPreventer()

    private let stateLock = NSLock()
    private var ftpServer: FTPServer?
    private var sftpServer: SFTPServer?
    private var status: ServiceStatus = .stopped
    private var activeConfig: ServerConfig?
    private var lifecycleGeneration: UInt64 = 0

    private let logLock = NSLock()
    private var logs: [LogEntry] = []
    private let maxLogCount = 500

    public var onStatusChanged: ((ServiceStatus) -> Void)?
    public var onLogAppended: ((LogEntry) -> Void)?

    public init() {
        SocketHelpers.ignoreSIGPIPE()
    }

    // MARK: - 配置持久化

    public static func loadSavedConfig() -> ServerConfig {
        guard let data = UserDefaults.standard.data(forKey: configDefaultsKey),
              let decoded = try? JSONDecoder().decode(ServerConfig.self, from: data) else {
            return ServerConfig.defaultConfig()
        }
        return decoded
    }

    public static func saveConfig(_ config: ServerConfig) {
        if let data = try? JSONEncoder().encode(config) {
            UserDefaults.standard.set(data, forKey: configDefaultsKey)
        }
    }

    public static func loadSavedPresets() -> [DirectoryPreset] {
        if let data = UserDefaults.standard.data(forKey: presetsDefaultsKey),
           let decoded = try? JSONDecoder().decode([DirectoryPreset].self, from: data) {
            return decoded
        }
        let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first?.path
            ?? (NSHomeDirectory() + "/Downloads")
        let desktop = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first?.path
            ?? (NSHomeDirectory() + "/Desktop")
        return [
            DirectoryPreset(name: L10n.t("下载目录（只读）", "Downloads (Read-Only)"), path: downloads, permission: .readOnly),
            DirectoryPreset(name: L10n.t("桌面目录（只读）", "Desktop (Read-Only)"), path: desktop, permission: .readOnly)
        ]
    }

    public static func savePresets(_ presets: [DirectoryPreset]) {
        if let data = try? JSONEncoder().encode(presets) {
            UserDefaults.standard.set(data, forKey: presetsDefaultsKey)
        }
    }

    public func updateSpeedLimits(downloadMBps: Double, uploadMBps: Double) {
        downloadLimiter.updateLimit(bytesPerSecond: max(0, downloadMBps) * 1024 * 1024)
        uploadLimiter.updateLimit(bytesPerSecond: max(0, uploadMBps) * 1024 * 1024)
    }

    // MARK: - 状态与日志查询

    public func currentStatus() -> ServiceStatus {
        stateLock.lock()
        let s = status
        stateLock.unlock()
        return s
    }

    public func currentActiveConfig() -> ServerConfig? {
        stateLock.lock()
        let c = activeConfig
        stateLock.unlock()
        return c
    }

    public func recentLogs() -> [LogEntry] {
        logLock.lock()
        let copy = logs
        logLock.unlock()
        return copy
    }

    public func clearLogs() {
        logLock.lock()
        logs.removeAll()
        logLock.unlock()
    }

    public func appendLog(_ level: LogLevel, source: String, message: String) {
        let entry = LogEntry(level: level, source: source, message: message)
        logLock.lock()
        logs.append(entry)
        if logs.count > maxLogCount {
            logs.removeFirst(logs.count - maxLogCount)
        }
        logLock.unlock()
        onLogAppended?(entry)
    }

    // MARK: - 启动与停止服务

    public func start(config: ServerConfig, completion: ((Result<Void, Error>) -> Void)? = nil) {
        Self.saveConfig(config)

        guard config.enableFTP || config.enableSFTP else {
            let err = NSError(
                domain: "ServerCoordinator",
                code: 10,
                userInfo: [NSLocalizedDescriptionKey: L10n.t("请至少启用 FTP 或 SFTP 中的一项服务。", "Please enable at least one service (FTP or SFTP).")]
            )
            setStatus(.error(err.localizedDescription))
            completion?(.failure(err))
            return
        }

        if config.enableFTP && config.enableSFTP && config.ftpPort == config.sftpPort {
            let err = NSError(
                domain: "ServerCoordinator",
                code: 11,
                userInfo: [NSLocalizedDescriptionKey: L10n.t("FTP 与 SFTP 端口不能相同（当前均为 \(config.ftpPort)）。", "FTP and SFTP cannot use the same port (\(config.ftpPort)).")]
            )
            setStatus(.error(err.localizedDescription))
            completion?(.failure(err))
            return
        }

        stop()

        stateLock.lock()
        lifecycleGeneration &+= 1
        let myGen = lifecycleGeneration
        status = .starting
        stateLock.unlock()
        onStatusChanged?(.starting)

        // 在后台线程执行端口绑定（包含可能的管理员授权弹窗等待），避免阻塞主界面
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self = self else { return }
            var boundFDs: [UInt16: Int32] = [:]
            do {
                let jail = try FileSystemJail(rootDirectory: config.rootDirectory, permission: config.permission)

                var bindRequests: [PortBindRequest] = []
                if config.enableFTP {
                    bindRequests.append(PortBindRequest(host: config.bindAddress, port: config.ftpPort))
                }
                if config.enableSFTP {
                    bindRequests.append(PortBindRequest(host: config.bindAddress, port: config.sftpPort))
                }

                self.appendLog(
                    .info,
                    source: L10n.t("系统", "System"),
                    message: L10n.t(
                        "正在准备启动服务，共享目录：\(jail.rootRealPath)，权限：\(config.permission.shortName)",
                        "Preparing to start server — shared directory: \(jail.rootRealPath), permission: \(config.permission.shortName)"
                    )
                )
                boundFDs = try PrivilegedPortBinder.bindListeners(bindRequests)

                // 严格校验生命周期代际：若绑定/授权期间用户已点击停止、退出或发起新一轮启动，立即释放全部 FD 退出
                guard self.isCurrentGeneration(myGen) else {
                    for fd in boundFDs.values {
                        SocketHelpers.closeQuietly(fd)
                    }
                    self.appendLog(
                        .info,
                        source: L10n.t("系统", "System"),
                        message: L10n.t("启动操作已在中途取消，已自动释放端口句柄", "Startup was cancelled; bound port sockets have been released")
                    )
                    completion?(.failure(SocketError.privilegedBindFailed(L10n.t("启动已取消", "Startup cancelled"))))
                    return
                }

                self.tracker.resetCounters()
                self.updateSpeedLimits(
                    downloadMBps: config.maxDownloadSpeedMBps,
                    uploadMBps: config.maxUploadSpeedMBps
                )

                var newFTP: FTPServer?
                var newSFTP: SFTPServer?

                if config.enableFTP, let ftpFD = boundFDs[config.ftpPort] {
                    let srv = FTPServer(
                        listenerFD: ftpFD,
                        config: config,
                        jail: jail,
                        tracker: self.tracker,
                        downloadLimiter: self.downloadLimiter,
                        uploadLimiter: self.uploadLimiter
                    ) { [weak self] level, src, msg in
                        self?.appendLog(level, source: src, message: msg)
                    }
                    newFTP = srv
                }

                if config.enableSFTP, let sftpFD = boundFDs[config.sftpPort] {
                    let srv = SFTPServer(
                        listenerFD: sftpFD,
                        config: config,
                        jail: jail,
                        tracker: self.tracker,
                        downloadLimiter: self.downloadLimiter,
                        uploadLimiter: self.uploadLimiter
                    ) { [weak self] level, src, msg in
                        self?.appendLog(level, source: src, message: msg)
                    }
                    newSFTP = srv
                }

                // 在锁内二次确认代际后才原子提交并启动监听
                self.stateLock.lock()
                if self.lifecycleGeneration != myGen {
                    self.stateLock.unlock()
                    for fd in boundFDs.values {
                        SocketHelpers.closeQuietly(fd)
                    }
                    completion?(.failure(SocketError.privilegedBindFailed(L10n.t("启动已取消", "Startup cancelled"))))
                    return
                }
                self.ftpServer = newFTP
                self.sftpServer = newSFTP
                self.activeConfig = config
                self.status = .running
                self.stateLock.unlock()

                if let ftp = newFTP {
                    ftp.start()
                    self.appendLog(
                        .info,
                        source: "FTP",
                        message: L10n.t(
                            "FTP 服务已启动，监听 \(config.bindAddress):\(config.ftpPort)（被动端口 \(config.ftpPassivePortStart)-\(config.ftpPassivePortEnd)）",
                            "FTP server started, listening on \(config.bindAddress):\(config.ftpPort) (passive ports \(config.ftpPassivePortStart)-\(config.ftpPassivePortEnd))"
                        )
                    )
                }
                if let sftp = newSFTP {
                    sftp.start()
                    self.appendLog(
                        .info,
                        source: "SFTP",
                        message: L10n.t(
                            "SFTP 服务已启动，监听 \(config.bindAddress):\(config.sftpPort)",
                            "SFTP server started, listening on \(config.bindAddress):\(config.sftpPort)"
                        )
                    )
                }

                if config.preventSleep {
                    self.sleepPreventer.start()
                }
                if config.enableBonjour {
                    self.bonjour.publish(
                        ftpPort: config.enableFTP ? config.ftpPort : nil,
                        sftpPort: config.enableSFTP ? config.sftpPort : nil
                    )
                }

                self.onStatusChanged?(.running)
                completion?(.success(()))
            } catch {
                for fd in boundFDs.values {
                    SocketHelpers.closeQuietly(fd)
                }
                if self.isCurrentGeneration(myGen) {
                    self.appendLog(
                        .error,
                        source: L10n.t("系统", "System"),
                        message: L10n.t("服务启动失败：\(error.localizedDescription)", "Failed to start server: \(error.localizedDescription)")
                    )
                    self.setStatus(.error(error.localizedDescription))
                }
                completion?(.failure(error))
            }
        }
    }

    public func republishBonjourIfRunning() {
        stateLock.lock()
        let running = (status == .running)
        let currentCfg = activeConfig
        stateLock.unlock()
        guard running, let cfg = currentCfg, cfg.enableBonjour else { return }
        bonjour.publish(
            ftpPort: cfg.enableFTP ? cfg.ftpPort : nil,
            sftpPort: cfg.enableSFTP ? cfg.sftpPort : nil
        )
    }

    public func stop() {
        stateLock.lock()
        lifecycleGeneration &+= 1
        let ftp = ftpServer
        let sftp = sftpServer
        let wasRunning = (ftp != nil || sftp != nil)
        ftpServer = nil
        sftpServer = nil
        activeConfig = nil
        status = .stopped
        stateLock.unlock()

        PrivilegedPortBinder.cancelPendingAuthorization()
        ftp?.stop()
        sftp?.stop()
        tracker.disconnectAll()
        bonjour.stop()
        sleepPreventer.stop()

        if wasRunning {
            appendLog(
                .info,
                source: L10n.t("系统", "System"),
                message: L10n.t("所有文件服务已停止", "All file servers stopped")
            )
        }
        onStatusChanged?(.stopped)
    }

    private func isCurrentGeneration(_ gen: UInt64) -> Bool {
        stateLock.lock()
        let match = (lifecycleGeneration == gen)
        stateLock.unlock()
        return match
    }

    private func setStatus(_ newStatus: ServiceStatus) {
        stateLock.lock()
        status = newStatus
        stateLock.unlock()
        onStatusChanged?(newStatus)
    }
}
