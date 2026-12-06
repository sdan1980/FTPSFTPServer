import Foundation
import Darwin

public final class FTPServer {
    private let acceptLoop: TCPAcceptLoop

    public init(
        listenerFD: Int32,
        config: ServerConfig,
        jail: FileSystemJail,
        tracker: TrafficTracker,
        downloadLimiter: BandwidthLimiter = BandwidthLimiter(bytesPerSecond: 0),
        uploadLimiter: BandwidthLimiter = BandwidthLimiter(bytesPerSecond: 0),
        maxConnections: Int = 64,
        logHandler: @escaping (LogLevel, String, String) -> Void
    ) {
        self.acceptLoop = TCPAcceptLoop(
            listenerFD: listenerFD,
            protocolTag: "FTP",
            queueLabel: "com.ftpsftpserver.ftp.accept",
            maxConnections: maxConnections,
            logHandler: logHandler,
            onLimitReached: { clientFD in
                if let busy = "421 Too many connections, please try again later.\r\n".data(using: .utf8) {
                    try? SocketHelpers.writeAll(fd: clientFD, data: busy)
                }
            },
            onAccept: { clientFD, releaseSlot in
                let session = FTPSession(
                    controlFD: clientFD,
                    config: config,
                    jail: jail,
                    tracker: tracker,
                    downloadLimiter: downloadLimiter,
                    uploadLimiter: uploadLimiter,
                    logHandler: logHandler
                )
                // 使用受 maxConnections 限制的独立线程执行阻塞会话，避免占满 GCD 公共线程池
                Thread.detachNewThread {
                    defer { releaseSlot() }
                    session.run()
                }
            }
        )
    }

    public func start() {
        acceptLoop.start()
    }

    public func stop() {
        acceptLoop.stop()
    }
}

private final class FTPSession {
    private let controlFD: Int32
    private let config: ServerConfig
    private let jail: FileSystemJail
    private let tracker: TrafficTracker
    private let downloadLimiter: BandwidthLimiter
    private let uploadLimiter: BandwidthLimiter
    private let logHandler: (LogLevel, String, String) -> Void

    private let remoteAddress: String
    private var sessionID: UUID!

    private var pendingUsername: String?
    private var isAuthenticated = false
    private var authFailureCount = 0
    private let maxAuthFailures = 6
    private var currentVirtualDir = "/"
    private var restartOffset: UInt64 = 0
    private var renameFromPath: ResolvedJailPath?

    // 数据通道与跨线程断开状态（唯一 close 权归会话线程，跨线程仅 shutdown）
    private let dataLock = NSLock()
    private var isForceDisconnected = false
    private var passiveListenerFD: Int32 = -1
    private var activeTargetHost: String?
    private var activeTargetPort: UInt16?
    private var activeDataFD: Int32 = -1

    init(
        controlFD: Int32,
        config: ServerConfig,
        jail: FileSystemJail,
        tracker: TrafficTracker,
        downloadLimiter: BandwidthLimiter,
        uploadLimiter: BandwidthLimiter,
        logHandler: @escaping (LogLevel, String, String) -> Void
    ) {
        self.controlFD = controlFD
        self.config = config
        self.jail = jail
        self.tracker = tracker
        self.downloadLimiter = downloadLimiter
        self.uploadLimiter = uploadLimiter
        self.logHandler = logHandler
        self.remoteAddress = SocketHelpers.getPeerAddress(fd: controlFD)
    }

    func run() {
        sessionID = tracker.registerConnection(
            protocolType: .ftp,
            remoteAddress: remoteAddress
        ) { [weak self] in
            self?.forceDisconnect()
        }
        logHandler(.info, "FTP", L10n.t("新连接来自 \(remoteAddress)", "New connection from \(remoteAddress)"))

        defer {
            closePassiveListener()
            closeActiveDataFD()
            SocketHelpers.closeQuietly(controlFD)
            tracker.unregisterConnection(sessionID)
            logHandler(.info, "FTP", L10n.t("连接已断开：\(remoteAddress)", "Disconnected: \(remoteAddress)"))
        }

        guard sendReply("220 FTP & SFTP Server Ready (UTF-8)") else { return }

        while true {
            let line: String
            do {
                guard let readLine = try SocketHelpers.readLineCRLF(fd: controlFD) else {
                    break
                }
                line = readLine
            } catch SocketError.lineTooLong {
                sendReply("500 Line too long.")
                break
            } catch {
                break
            }
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { continue }

            let (cmd, arg) = parseCommand(trimmed)
            if !handleCommand(cmd, arg: arg) {
                break
            }
        }
    }

    private func forceDisconnect() {
        dataLock.lock()
        isForceDisconnected = true
        let pfd = passiveListenerFD
        let dfd = activeDataFD
        dataLock.unlock()

        // 仅执行 shutdown 唤醒阻塞中的 I/O，不跨线程 close，避免复用后误关他人 FD
        SocketHelpers.shutdownOnly(pfd)
        SocketHelpers.shutdownOnly(dfd)
        SocketHelpers.shutdownOnly(controlFD)
    }

    private func isDisconnected() -> Bool {
        dataLock.lock()
        let v = isForceDisconnected
        dataLock.unlock()
        return v
    }

    private func parseCommand(_ line: String) -> (String, String) {
        if let spaceIdx = line.firstIndex(of: " ") {
            let cmd = String(line[..<spaceIdx]).uppercased()
            let arg = String(line[line.index(after: spaceIdx)...])
            return (cmd, arg)
        }
        return (line.uppercased(), "")
    }

    @discardableResult
    private func sendReply(_ message: String) -> Bool {
        guard let data = (message + "\r\n").data(using: .utf8) else { return false }
        do {
            try SocketHelpers.writeAll(fd: controlFD, data: data)
            return true
        } catch {
            return false
        }
    }

    private func handleCommand(_ cmd: String, arg: String) -> Bool {
        switch cmd {
        case "QUIT":
            sendReply("221 Goodbye.")
            return false
        case "NOOP":
            return sendReply("200 NOOP ok.")
        case "SYST":
            return sendReply("215 UNIX Type: L8")
        case "FEAT":
            let feat = [
                "211-Features:",
                " UTF8",
                " PASV",
                " EPSV",
                " SIZE",
                " MDTM",
                " REST STREAM",
                " MLST type*;size*;modify*;",
                " MLSD",
                "211 End"
            ].joined(separator: "\r\n")
            return sendReply(feat)
        case "OPTS":
            if arg.uppercased().hasPrefix("UTF8") {
                return sendReply("200 Always in UTF8 mode.")
            }
            return sendReply("501 Option not understood.")
        case "USER":
            pendingUsername = arg
            isAuthenticated = false
            if config.ftpAllowAnonymous && (arg.lowercased() == "anonymous" || arg.lowercased() == "ftp") {
                return sendReply("331 Guest login ok, send password (or empty).")
            }
            return sendReply("331 Please specify the password.")
        case "PASS":
            return handlePass(arg)
        default:
            break
        }

        guard isAuthenticated else {
            return sendReply("530 Please login with USER and PASS.")
        }

        switch cmd {
        case "TYPE":
            return sendReply("200 Switching to \(arg.uppercased() == "A" ? "ASCII" : "Binary") mode.")
        case "MODE":
            return sendReply("200 Mode set to S.")
        case "STRU":
            return sendReply("200 Structure set to F.")
        case "PWD", "XPWD":
            let escaped = currentVirtualDir.replacingOccurrences(of: "\"", with: "\"\"")
            return sendReply("257 \"\(escaped)\" is the current directory.")
        case "CWD", "XCWD":
            return handleCWD(arg)
        case "CDUP", "XCUP":
            return handleCWD("..")
        case "PASV":
            return handlePASV()
        case "EPSV":
            return handleEPSV()
        case "PORT":
            return handlePORT(arg)
        case "REST":
            if let offset = UInt64(arg.trimmingCharacters(in: .whitespaces)) {
                restartOffset = offset
                return sendReply("350 Restart position accepted (\(offset)).")
            }
            return sendReply("501 Invalid REST offset.")
        case "SIZE":
            return handleSIZE(arg)
        case "MDTM":
            return handleMDTM(arg)
        case "LIST":
            return handleLIST(arg, namesOnly: false, machineFormat: false)
        case "NLST":
            return handleLIST(arg, namesOnly: true, machineFormat: false)
        case "MLSD":
            return handleLIST(arg, namesOnly: false, machineFormat: true)
        case "MLST":
            return handleMLST(arg)
        case "RETR":
            return handleRETR(arg)
        case "STOR":
            return handleSTOR(arg, append: false)
        case "APPE":
            return handleSTOR(arg, append: true)
        case "MKD", "XMKD":
            return handleMKD(arg)
        case "RMD", "XRMD":
            return handleRMD(arg)
        case "DELE":
            return handleDELE(arg)
        case "RNFR":
            return handleRNFR(arg)
        case "RNTO":
            return handleRNTO(arg)
        case "ABOR":
            closeActiveDataFD()
            closePassiveListener()
            return sendReply("226 Abort successful.")
        default:
            return sendReply("502 Command '\(cmd)' not implemented.")
        }
    }

    // MARK: - 认证

    private func handlePass(_ password: String) -> Bool {
        guard let user = pendingUsername else {
            return sendReply("503 Login with USER first.")
        }
        if config.ftpAllowAnonymous && (user.lowercased() == "anonymous" || user.lowercased() == "ftp") {
            isAuthenticated = true
            tracker.updateUsername(id: sessionID, username: "anonymous")
            logHandler(.info, "FTP", L10n.t("\(remoteAddress) 匿名登录成功", "\(remoteAddress) logged in anonymously"))
            return sendReply("230 Anonymous login successful.")
        }
        if ConstantTime.equals(user, config.username) && ConstantTime.equals(password, config.password) {
            isAuthenticated = true
            tracker.updateUsername(id: sessionID, username: user)
            logHandler(.info, "FTP", L10n.t("\(remoteAddress) 用户 \(user) 登录成功", "\(remoteAddress) user \(user) logged in"))
            return sendReply("230 Login successful.")
        }
        authFailureCount += 1
        logHandler(.warning, "FTP", L10n.t("\(remoteAddress) 用户 \(user) 登录失败（账密错误，第 \(authFailureCount) 次）", "\(remoteAddress) user \(user) authentication failed (attempt #\(authFailureCount))"))
        Thread.sleep(forTimeInterval: 0.3)
        if authFailureCount >= maxAuthFailures {
            sendReply("421 Too many failed login attempts.")
            return false
        }
        return sendReply("530 Login incorrect.")
    }

    // MARK: - 目录导航与元信息

    private func handleCWD(_ arg: String) -> Bool {
        let target = arg.isEmpty ? "/" : arg
        guard let resolved = jail.resolve(target, relativeTo: currentVirtualDir) else {
            return sendReply("550 Access denied.")
        }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: resolved.realURL.path, isDirectory: &isDir), isDir.boolValue else {
            return sendReply("550 Failed to change directory.")
        }
        currentVirtualDir = resolved.virtualPath
        return sendReply("250 Directory successfully changed.")
    }

    private func handleSIZE(_ arg: String) -> Bool {
        guard let resolved = jail.resolve(arg, relativeTo: currentVirtualDir),
              let attrs = try? FileManager.default.attributesOfItem(atPath: resolved.realURL.path),
              (attrs[.type] as? FileAttributeType) == .typeRegular,
              let size = (attrs[.size] as? NSNumber)?.uint64Value else {
            return sendReply("550 Could not get file size.")
        }
        return sendReply("213 \(size)")
    }

    private func handleMDTM(_ arg: String) -> Bool {
        guard let resolved = jail.resolve(arg, relativeTo: currentVirtualDir),
              let attrs = try? FileManager.default.attributesOfItem(atPath: resolved.realURL.path),
              let modDate = attrs[.modificationDate] as? Date else {
            return sendReply("550 Could not get file modification time.")
        }
        return sendReply("213 \(FileSystemJail.formatUTCCompactTimestamp(modDate))")
    }

    private func handleMLST(_ arg: String) -> Bool {
        let target = arg.isEmpty ? currentVirtualDir : arg
        guard let resolved = jail.resolve(target, relativeTo: currentVirtualDir),
              let facts = FileSystemJail.mlsdFacts(for: resolved.realURL, displayName: resolved.virtualPath) else {
            return sendReply("550 File not found.")
        }
        return sendReply("250-Listing \(resolved.virtualPath)\r\n \(facts)\r\n250 End")
    }

    // MARK: - 被动/主动数据通道

    private func bindPassiveSocket() -> (fd: Int32, port: UInt16)? {
        closePassiveListener()
        activeTargetHost = nil
        activeTargetPort = nil

        let bindHost = SocketHelpers.getLocalIPv4Address(fd: controlFD) ?? "0.0.0.0"
        let startPort = min(config.ftpPassivePortStart, config.ftpPassivePortEnd)
        let endPort = max(config.ftpPassivePortStart, config.ftpPassivePortEnd)

        if startPort >= 1024 && endPort >= startPort {
            let count = Int(endPort - startPort) + 1
            let maxAttempts = min(count, 128)
            let randomStart = Int.random(in: 0..<count)
            for offset in 0..<maxAttempts {
                let candidate = startPort + UInt16((randomStart + offset) % count)
                if let (fd, actual) = try? SocketHelpers.bindTCPListener(host: bindHost, port: candidate, backlog: 1) {
                    dataLock.lock()
                    passiveListenerFD = fd
                    dataLock.unlock()
                    return (fd, actual)
                }
            }
        }

        // 回退到系统随机高位端口
        if let (fd, actual) = try? SocketHelpers.bindTCPListener(host: bindHost, port: 0, backlog: 1) {
            dataLock.lock()
            passiveListenerFD = fd
            dataLock.unlock()
            return (fd, actual)
        }
        return nil
    }

    private func handlePASV() -> Bool {
        guard let (_, port) = bindPassiveSocket() else {
            return sendReply("425 Failed to enter passive mode.")
        }
        // 多网卡自适应：直接使用当前控制连接所接入的本机网卡 IP！
        let localIP = SocketHelpers.getLocalIPv4Address(fd: controlFD)
            ?? NetworkInterfaceMonitor.enumerateInterfaces().first?.ipAddress
            ?? "127.0.0.1"
        let octets = localIP.split(separator: ".")
        guard octets.count == 4 else {
            return sendReply("425 Could not determine local IPv4 address.")
        }
        let p1 = port / 256
        let p2 = port % 256
        return sendReply("227 Entering Passive Mode (\(octets[0]),\(octets[1]),\(octets[2]),\(octets[3]),\(p1),\(p2)).")
    }

    private func handleEPSV() -> Bool {
        guard let (_, port) = bindPassiveSocket() else {
            return sendReply("425 Failed to enter extended passive mode.")
        }
        return sendReply("229 Entering Extended Passive Mode (|||\(port)|)")
    }

    private func handlePORT(_ arg: String) -> Bool {
        closePassiveListener()
        let parts = arg.split(separator: ",").compactMap { UInt8($0.trimmingCharacters(in: .whitespaces)) }
        guard parts.count == 6 else {
            return sendReply("501 Syntax error in PORT command.")
        }
        let targetHost = "\(parts[0]).\(parts[1]).\(parts[2]).\(parts[3])"
        let targetPort = (UInt16(parts[4]) << 8) | UInt16(parts[5])
        // P1-2: 防止 FTP Bounce (SSRF) 攻击，PORT 目标 IP 必须与当前控制连接对端 IP 一致
        guard let peerIP = SocketHelpers.getPeerIPv4Address(fd: controlFD), peerIP == targetHost else {
            logHandler(.warning, "FTP", L10n.t("拒绝异常 PORT 请求 \(targetHost):\(targetPort)（与来源 \(remoteAddress) 不匹配）", "Rejected PORT request \(targetHost):\(targetPort) (mismatch with peer \(remoteAddress))"))
            return sendReply("504 PORT target IP must match control connection IP.")
        }
        guard targetPort >= 1024 else {
            return sendReply("504 PORT target port must be >= 1024.")
        }
        activeTargetHost = targetHost
        activeTargetPort = targetPort
        return sendReply("200 PORT command successful.")
    }

    private func openDataConnection() -> Int32? {
        dataLock.lock()
        let pfd = passiveListenerFD
        passiveListenerFD = -1
        dataLock.unlock()

        if pfd >= 0 {
            defer { SocketHelpers.closeQuietly(pfd) }
            let expectedPeerIP = SocketHelpers.getPeerIPv4Address(fd: controlFD)
            // 分段 poll（每 250ms 检查一次断开标志），并校验连入被动端口的来源 IP 与控制连接一致
            let deadline = ProcessInfo.processInfo.systemUptime + 20.0
            while ProcessInfo.processInfo.systemUptime < deadline {
                if isDisconnected() { return nil }
                var pollItem = pollfd(fd: pfd, events: Int16(POLLIN), revents: 0)
                let pr = poll(&pollItem, 1, 250)
                if pr < 0 {
                    if errno == EINTR { continue }
                    return nil
                }
                if pr == 0 { continue }
                if (pollItem.revents & Int16(POLLERR | POLLHUP | POLLNVAL)) != 0 {
                    return nil
                }
                if isDisconnected() { return nil }

                let conn = accept(pfd, nil, nil)
                if conn < 0 {
                    if errno == EINTR || errno == EAGAIN || errno == ECONNABORTED { continue }
                    return nil
                }

                if let expected = expectedPeerIP,
                   let dataPeerIP = SocketHelpers.getPeerIPv4Address(fd: conn),
                   dataPeerIP != expected {
                    logHandler(
                        .warning,
                        "FTP",
                        L10n.t(
                            "拒绝异常 PASV 数据连接来自 \(dataPeerIP)（与控制连接 \(expected) 不匹配）",
                            "Rejected PASV data connection from \(dataPeerIP) (mismatch with control peer \(expected))"
                        )
                    )
                    SocketHelpers.closeQuietly(conn)
                    continue
                }

                SocketHelpers.configureClientSocket(conn, timeoutSeconds: 120)
                dataLock.lock()
                let alreadyClosed = isForceDisconnected
                if !alreadyClosed {
                    activeDataFD = conn
                }
                dataLock.unlock()
                if alreadyClosed {
                    SocketHelpers.closeQuietly(conn)
                    return nil
                }
                return conn
            }
            return nil
        }

        if let host = activeTargetHost, let port = activeTargetPort {
            activeTargetHost = nil
            activeTargetPort = nil
            // 使用带 10 秒超时的非阻塞 connect，避免不可达 IP 阻塞线程 75 秒
            guard let fd = SocketHelpers.connectWithTimeout(host: host, port: port, timeoutMs: 10_000) else {
                return nil
            }
            SocketHelpers.configureClientSocket(fd, timeoutSeconds: 120)
            dataLock.lock()
            let alreadyClosed = isForceDisconnected
            if !alreadyClosed {
                activeDataFD = fd
            }
            dataLock.unlock()
            if alreadyClosed {
                SocketHelpers.closeQuietly(fd)
                return nil
            }
            return fd
        }

        return nil
    }

    private func closePassiveListener() {
        dataLock.lock()
        let fd = passiveListenerFD
        passiveListenerFD = -1
        dataLock.unlock()
        if fd >= 0 {
            SocketHelpers.closeQuietly(fd)
        }
    }

    private func closeActiveDataFD() {
        dataLock.lock()
        let fd = activeDataFD
        activeDataFD = -1
        dataLock.unlock()
        if fd >= 0 {
            SocketHelpers.closeQuietly(fd)
        }
    }

    // MARK: - 列表、下载与上传

    private func handleLIST(_ rawArg: String, namesOnly: Bool, machineFormat: Bool) -> Bool {
        // 忽略常见客户端附加的 -la / -a 参数
        var targetArg = rawArg.trimmingCharacters(in: .whitespaces)
        if targetArg.hasPrefix("-") {
            if let space = targetArg.firstIndex(of: " ") {
                targetArg = String(targetArg[targetArg.index(after: space)...]).trimmingCharacters(in: .whitespaces)
            } else {
                targetArg = ""
            }
        }

        let pathToResolve = targetArg.isEmpty ? currentVirtualDir : targetArg
        guard let resolved = jail.resolve(pathToResolve, relativeTo: currentVirtualDir) else {
            return sendReply("550 Access denied.")
        }

        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: resolved.realURL.path, isDirectory: &isDir) else {
            return sendReply("550 Directory or file not found.")
        }

        guard sendReply("150 Here comes the directory listing.") else { return false }
        guard let dataFD = openDataConnection() else {
            return sendReply("425 Failed to establish data connection.")
        }
        defer { closeActiveDataFD() }

        var lines: [String] = []
        if isDir.boolValue {
            let items = (try? FileManager.default.contentsOfDirectory(
                at: resolved.realURL,
                includingPropertiesForKeys: nil,
                options: []
            )) ?? []
            let sorted = items.sorted { $0.lastPathComponent.localizedCaseInsensitiveCompare($1.lastPathComponent) == .orderedAscending }
            for itemURL in sorted {
                let name = itemURL.lastPathComponent
                if name == ".DS_Store" { continue }
                if namesOnly {
                    lines.append(name)
                } else if machineFormat {
                    if let line = FileSystemJail.mlsdFacts(for: itemURL, displayName: name) {
                        lines.append(line)
                    }
                } else {
                    if let line = FileSystemJail.unixListLine(for: itemURL, displayName: name) {
                        lines.append(line)
                    }
                }
            }
        } else {
            let name = resolved.realURL.lastPathComponent
            if namesOnly {
                lines.append(name)
            } else if machineFormat {
                if let line = FileSystemJail.mlsdFacts(for: resolved.realURL, displayName: name) {
                    lines.append(line)
                }
            } else if let line = FileSystemJail.unixListLine(for: resolved.realURL, displayName: name) {
                lines.append(line)
            }
        }

        let payload = lines.isEmpty ? "" : (lines.joined(separator: "\r\n") + "\r\n")
        if let data = payload.data(using: .utf8), !data.isEmpty {
            do {
                try SocketHelpers.writeAll(fd: dataFD, data: data)
            } catch {
                return sendReply("426 Connection closed; transfer aborted.")
            }
        }

        return sendReply("226 Directory send OK.")
    }

    private func handleRETR(_ arg: String) -> Bool {
        let offset = restartOffset
        restartOffset = 0

        guard let resolved = jail.resolve(arg, relativeTo: currentVirtualDir) else {
            return sendReply("550 Access denied.")
        }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: resolved.realURL.path, isDirectory: &isDir), !isDir.boolValue else {
            return sendReply("550 File not found.")
        }
        guard let handle = try? FileHandle(forReadingFrom: resolved.realURL) else {
            return sendReply("550 Failed to open file.")
        }
        defer { try? handle.close() }

        if offset > 0 {
            do {
                try handle.seek(toOffset: offset)
            } catch {
                return sendReply("550 Failed to seek offset.")
            }
        }

        guard sendReply("150 Opening BINARY mode data connection for \(resolved.virtualPath).") else { return false }
        guard let dataFD = openDataConnection() else {
            return sendReply("425 Failed to establish data connection.")
        }
        defer {
            closeActiveDataFD()
            tracker.updateCurrentFile(id: sessionID, file: nil)
        }

        tracker.updateCurrentFile(id: sessionID, file: "↓ \(resolved.realURL.lastPathComponent)")
        logHandler(.info, "FTP", L10n.t("\(remoteAddress) 开始下载 \(resolved.virtualPath)", "\(remoteAddress) started downloading \(resolved.virtualPath)"))

        let chunkSize = 64 * 1024
        var totalTransferred: UInt64 = 0
        do {
            while !isDisconnected() {
                guard let chunk = try handle.read(upToCount: chunkSize), !chunk.isEmpty else {
                    break
                }
                downloadLimiter.consume(bytes: chunk.count) { [weak self] in
                    self?.isDisconnected() ?? true
                }
                if isDisconnected() {
                    throw SocketError.disconnected
                }
                try SocketHelpers.writeAll(fd: dataFD, data: chunk)
                totalTransferred += UInt64(chunk.count)
                tracker.recordBytesSent(id: sessionID, count: UInt64(chunk.count))
            }
            if isDisconnected() {
                throw SocketError.disconnected
            }
            logHandler(.info, "FTP", L10n.t("\(remoteAddress) 下载完成 \(resolved.virtualPath) (\(ByteFormatting.formatBytes(totalTransferred)))", "\(remoteAddress) finished downloading \(resolved.virtualPath) (\(ByteFormatting.formatBytes(totalTransferred)))"))
            return sendReply("226 Transfer complete.")
        } catch {
            logHandler(.warning, "FTP", L10n.t("\(remoteAddress) 下载中断 \(resolved.virtualPath)：\(error.localizedDescription)", "\(remoteAddress) download interrupted \(resolved.virtualPath): \(error.localizedDescription)"))
            return sendReply("426 Transfer aborted.")
        }
    }

    private func handleSTOR(_ arg: String, append: Bool) -> Bool {
        let offset = restartOffset
        restartOffset = 0

        guard let resolved = jail.resolve(arg, relativeTo: currentVirtualDir) else {
            return sendReply("550 Access denied.")
        }
        let exists = FileManager.default.fileExists(atPath: resolved.realURL.path)
        guard jail.canWrite(targetExists: exists) else {
            logHandler(.warning, "FTP", L10n.t("\(remoteAddress) 拒绝写入 \(resolved.virtualPath)（当前权限：\(jail.permission.shortName)）", "\(remoteAddress) write denied for \(resolved.virtualPath) (permission: \(jail.permission.shortName))"))
            return sendReply("550 Permission denied.")
        }

        let parentDir = resolved.realURL.deletingLastPathComponent()
        var parentIsDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: parentDir.path, isDirectory: &parentIsDir), parentIsDir.boolValue else {
            return sendReply("550 Parent directory does not exist.")
        }

        // 先建立数据连接，确认通道就绪后再创建/截断目标文件，避免建连失败时误将已有文件清空成 0 字节
        guard sendReply("150 Ok to send data.") else { return false }
        guard let dataFD = openDataConnection() else {
            return sendReply("425 Failed to establish data connection.")
        }
        defer {
            closeActiveDataFD()
            tracker.updateCurrentFile(id: sessionID, file: nil)
        }

        let existsNow = FileManager.default.fileExists(atPath: resolved.realURL.path)
        guard jail.canWrite(targetExists: existsNow) else {
            logHandler(.warning, "FTP", L10n.t("\(remoteAddress) 拒绝写入 \(resolved.virtualPath)（当前权限：\(jail.permission.shortName)）", "\(remoteAddress) write denied for \(resolved.virtualPath) (permission: \(jail.permission.shortName))"))
            return sendReply("550 Permission denied.")
        }

        if !existsNow {
            guard FileManager.default.createFile(atPath: resolved.realURL.path, contents: nil, attributes: nil) else {
                return sendReply("550 Could not create file.")
            }
        }

        guard let handle = try? FileHandle(forWritingTo: resolved.realURL) else {
            return sendReply("550 Failed to open file for writing.")
        }
        defer { try? handle.close() }

        do {
            if append {
                try handle.seekToEnd()
            } else if offset > 0 {
                try handle.seek(toOffset: offset)
            } else {
                try handle.truncate(atOffset: 0)
            }
        } catch {
            return sendReply("550 Failed to prepare file for writing.")
        }

        tracker.updateCurrentFile(id: sessionID, file: "↑ \(resolved.realURL.lastPathComponent)")
        logHandler(.info, "FTP", L10n.t("\(remoteAddress) 开始上传 \(resolved.virtualPath)", "\(remoteAddress) started uploading \(resolved.virtualPath)"))

        let chunkCapacity = 64 * 1024
        var buf = Data(count: chunkCapacity)
        var totalReceived: UInt64 = 0
        do {
            while !isDisconnected() {
                let n = buf.withUnsafeMutableBytes { rawBuf -> Int in
                    guard let base = rawBuf.baseAddress else { return -1 }
                    return recv(dataFD, base, chunkCapacity, 0)
                }
                if n < 0 {
                    if errno == EINTR { continue }
                    logHandler(.warning, "FTP", L10n.t("\(remoteAddress) 上传中断 \(resolved.virtualPath)", "\(remoteAddress) upload interrupted \(resolved.virtualPath)"))
                    return sendReply("426 Transfer aborted.")
                }
                if n == 0 { break }
                uploadLimiter.consume(bytes: n) { [weak self] in
                    self?.isDisconnected() ?? true
                }
                if isDisconnected() {
                    logHandler(.warning, "FTP", L10n.t("\(remoteAddress) 上传被强制中止 \(resolved.virtualPath)", "\(remoteAddress) upload aborted \(resolved.virtualPath)"))
                    return sendReply("426 Transfer aborted.")
                }
                try handle.write(contentsOf: buf.prefix(n))
                totalReceived += UInt64(n)
                tracker.recordBytesReceived(id: sessionID, count: UInt64(n))
            }
        } catch {
            logHandler(.error, "FTP", L10n.t("\(remoteAddress) 写入磁盘失败 \(resolved.virtualPath)：\(error.localizedDescription)", "\(remoteAddress) disk write failed \(resolved.virtualPath): \(error.localizedDescription)"))
            return sendReply("451 Local file write error (disk full or I/O error).")
        }

        logHandler(.info, "FTP", L10n.t("\(remoteAddress) 上传完成 \(resolved.virtualPath) (\(ByteFormatting.formatBytes(totalReceived)))", "\(remoteAddress) finished uploading \(resolved.virtualPath) (\(ByteFormatting.formatBytes(totalReceived)))"))
        return sendReply("226 Transfer complete.")
    }

    // MARK: - 目录与文件修改操作

    private func handleMKD(_ arg: String) -> Bool {
        guard jail.canCreateDirectory else {
            return sendReply("550 Permission denied.")
        }
        guard let resolved = jail.resolve(arg, relativeTo: currentVirtualDir) else {
            return sendReply("550 Access denied.")
        }
        do {
            try FileManager.default.createDirectory(at: resolved.realURL, withIntermediateDirectories: false, attributes: nil)
            logHandler(.info, "FTP", L10n.t("\(remoteAddress) 新建目录 \(resolved.virtualPath)", "\(remoteAddress) created directory \(resolved.virtualPath)"))
            return sendReply("257 \"\(resolved.virtualPath)\" created.")
        } catch {
            return sendReply("550 Create directory failed.")
        }
    }

    private func handleRMD(_ arg: String) -> Bool {
        guard jail.canDeleteOrRename else {
            return sendReply("550 Permission denied.")
        }
        guard let resolved = jail.resolve(arg, relativeTo: currentVirtualDir),
              resolved.virtualPath != "/" else {
            return sendReply("550 Access denied.")
        }
        do {
            try jail.removeEmptyDirectoryOnly(at: resolved.realURL)
            logHandler(.info, "FTP", L10n.t("\(remoteAddress) 删除空目录 \(resolved.virtualPath)", "\(remoteAddress) removed directory \(resolved.virtualPath)"))
            return sendReply("250 Directory removed.")
        } catch JailRemovalError.notEmpty {
            return sendReply("550 Directory not empty.")
        } catch {
            return sendReply("550 Remove directory failed.")
        }
    }

    private func handleDELE(_ arg: String) -> Bool {
        guard jail.canDeleteOrRename else {
            return sendReply("550 Permission denied.")
        }
        guard let resolved = jail.resolve(arg, relativeTo: currentVirtualDir),
              resolved.virtualPath != "/" else {
            return sendReply("550 Access denied.")
        }
        do {
            try jail.removeFileOnly(at: resolved.realURL)
            logHandler(.info, "FTP", L10n.t("\(remoteAddress) 删除文件 \(resolved.virtualPath)", "\(remoteAddress) deleted file \(resolved.virtualPath)"))
            return sendReply("250 File deleted.")
        } catch JailRemovalError.isDirectory {
            return sendReply("550 Cannot delete directory with DELE; use RMD.")
        } catch {
            return sendReply("550 Delete failed.")
        }
    }

    private func handleRNFR(_ arg: String) -> Bool {
        guard jail.canDeleteOrRename else {
            return sendReply("550 Permission denied.")
        }
        guard let resolved = jail.resolve(arg, relativeTo: currentVirtualDir),
              resolved.virtualPath != "/",
              FileManager.default.fileExists(atPath: resolved.realURL.path) else {
            return sendReply("550 File or directory not found.")
        }
        renameFromPath = resolved
        return sendReply("350 Ready for RNTO.")
    }

    private func handleRNTO(_ arg: String) -> Bool {
        guard jail.canDeleteOrRename, let from = renameFromPath else {
            renameFromPath = nil
            return sendReply("503 RNFR required first.")
        }
        renameFromPath = nil
        guard let to = jail.resolve(arg, relativeTo: currentVirtualDir) else {
            return sendReply("550 Access denied.")
        }
        do {
            try FileManager.default.moveItem(at: from.realURL, to: to.realURL)
            logHandler(.info, "FTP", L10n.t("\(remoteAddress) 重命名 \(from.virtualPath) -> \(to.virtualPath)", "\(remoteAddress) renamed \(from.virtualPath) -> \(to.virtualPath)"))
            return sendReply("250 Rename successful.")
        } catch {
            return sendReply("550 Rename failed.")
        }
    }
}
