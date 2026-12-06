import Foundation
import Darwin

public struct PortBindRequest {
    public let host: String
    public let port: UInt16

    public init(host: String, port: UInt16) {
        self.host = host
        self.port = port
    }
}

/// 统一端口绑定器：
/// - 端口 >= 1024：直接在本进程内绑定，不弹窗
/// - 端口 < 1024（如 21 / 22）：先尝试直接绑定，若 EACCES 则通过内置 PortBinder 弹出一次原生系统管理员确认框，
///   在一次授权内批量绑定所有特权端口并通过 SCM_RIGHTS 移交 FD 给普通权限的主进程。
public enum PrivilegedPortBinder {
    private static let authLock = NSLock()
    private static var activeAuthProcess: Process?
    private static var activeAuthUnixFD: Int32 = -1
    private static var authCancelled = false

    /// 取消正在等待管理员授权弹窗的 osascript 子进程（用于用户中途点停止或退出）
    public static func cancelPendingAuthorization() {
        authLock.lock()
        authCancelled = true
        let proc = activeAuthProcess
        let fd = activeAuthUnixFD
        authLock.unlock()

        if let p = proc, p.isRunning {
            p.terminate()
        }
        if fd >= 0 {
            SocketHelpers.shutdownOnly(fd)
        }
    }

    public static func bindListeners(_ requests: [PortBindRequest]) throws -> [UInt16: Int32] {
        var bound: [UInt16: Int32] = [:]
        var needPrivilege: [PortBindRequest] = []

        do {
            for req in requests {
                if req.port >= 1024 {
                    let (fd, _) = try SocketHelpers.bindTCPListener(host: req.host, port: req.port)
                    bound[req.port] = fd
                } else {
                    do {
                        let (fd, _) = try SocketHelpers.bindTCPListener(host: req.host, port: req.port)
                        bound[req.port] = fd
                    } catch SocketError.bindFailed(_, let err) where err == EACCES {
                        needPrivilege.append(req)
                    }
                }
            }

            if !needPrivilege.isEmpty {
                let privilegedFDs = try bindViaHelper(needPrivilege)
                for (port, fd) in privilegedFDs {
                    bound[port] = fd
                }
            }
            return bound
        } catch {
            // 若任一端口失败，关闭已绑定端口防止泄漏
            for fd in bound.values {
                SocketHelpers.closeQuietly(fd)
            }
            throw error
        }
    }

    private static func locateHelperBinary() -> String? {
        let fm = FileManager.default
        if let execURL = Bundle.main.executableURL {
            let candidate = execURL.deletingLastPathComponent().appendingPathComponent("PortBinder").path
            if fm.isExecutableFile(atPath: candidate) {
                return candidate
            }
        }
        if let arg0 = ProcessInfo.processInfo.arguments.first {
            let candidate = URL(fileURLWithPath: arg0)
                .deletingLastPathComponent()
                .appendingPathComponent("PortBinder")
                .path
            if fm.isExecutableFile(atPath: candidate) {
                return candidate
            }
        }
        return nil
    }

    private static func bindViaHelper(_ requests: [PortBindRequest]) throws -> [UInt16: Int32] {
        guard let helperPath = locateHelperBinary() else {
            throw SocketError.privilegedBindFailed(
                L10n.t(
                    "未找到特权端口绑定助手 PortBinder。请改用 1024 以上端口（如 2121 / 2222），或重新构建完整应用包。",
                    "Privileged port helper PortBinder was not found. Use a port above 1024 (e.g. 2121 / 2222) or rebuild the complete app bundle."
                )
            )
        }

        // 在 0o700 私有临时目录中创建 0o600 Unix Socket（root 天然可连，杜绝本机其他低权限进程抢连注入）
        let tempDir = "/tmp/ftpsftp-bind-\(UUID().uuidString.prefix(12))"
        guard mkdir(tempDir, 0o700) == 0 else {
            throw SocketError.privilegedBindFailed(
                L10n.t("无法创建临时移交目录 (errno=\(errno))", "Failed to create temporary handoff directory (errno=\(errno))")
            )
        }
        let socketPath = "\(tempDir)/s.sock"

        let rawServerFD = socket(AF_UNIX, SOCK_STREAM, 0)
        guard rawServerFD >= 0 else {
            rmdir(tempDir)
            throw SocketError.privilegedBindFailed(
                L10n.t("无法创建本地移交通道 (errno=\(errno))", "Failed to create local handoff socket (errno=\(errno))")
            )
        }

        let fdCloseLock = NSLock()
        var closedServerFD = false
        let closeServerFDOnce: () -> Void = {
            fdCloseLock.lock()
            let shouldClose = !closedServerFD
            closedServerFD = true
            fdCloseLock.unlock()
            if shouldClose {
                SocketHelpers.closeQuietly(rawServerFD)
            }
        }

        defer {
            authLock.lock()
            activeAuthProcess = nil
            activeAuthUnixFD = -1
            authLock.unlock()
            closeServerFDOnce()
            unlink(socketPath)
            rmdir(tempDir)
        }

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = Array(socketPath.utf8)
        withUnsafeMutableBytes(of: &addr.sun_path) { buf in
            buf.initializeMemory(as: UInt8.self, repeating: 0)
            for (i, b) in pathBytes.enumerated() where i < buf.count - 1 {
                buf[i] = b
            }
        }

        let bindRes = withUnsafePointer(to: &addr) { ptr -> Int32 in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { saPtr in
                bind(rawServerFD, saPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bindRes == 0, listen(rawServerFD, 1) == 0 else {
            throw SocketError.privilegedBindFailed(
                L10n.t("本地移交通道初始化失败 (errno=\(errno))", "Failed to initialize local handoff channel (errno=\(errno))")
            )
        }
        chmod(socketPath, 0o600)

        // 构造单次 osascript 管理员授权命令
        let escapedHelper = shellEscape(helperPath)
        let escapedSock = shellEscape(socketPath)
        let specArgs = requests.map { shellEscape("\($0.host):\($0.port)") }.joined(separator: " ")
        let shellCmd = "\(escapedHelper) \(escapedSock) \(specArgs)"
        let appleScriptEscaped = shellCmd
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        let portListText = requests.map { "\($0.port)" }.joined(separator: L10n.t("、", ", "))
        let promptText = L10n.t(
            "FTP & SFTP Server 需要管理员授权以监听默认端口（\(portListText)）。文件服务本身仍将以当前普通用户权限运行。",
            "FTP & SFTP Server needs administrator permission to listen on privileged port(s) (\(portListText)). The file server itself still runs as your standard user."
        )
        let appleScript = "do shell script \"\(appleScriptEscaped)\" with prompt \"\(promptText)\" with administrator privileges"

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", appleScript]
        let stderrPipe = Pipe()
        process.standardError = stderrPipe
        process.standardOutput = Pipe()

        authLock.lock()
        authCancelled = false
        activeAuthProcess = process
        activeAuthUnixFD = rawServerFD
        authLock.unlock()

        let resultLock = NSLock()
        let group = DispatchGroup()
        var receivedFDs: [UInt16: Int32] = [:]
        var receiveError: Error?

        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            defer { group.leave() }

            // 分段 poll 等待 Helper 连接（最长 120 秒，每 250ms 响应一次取消）
            var waitedMs = 0
            var ready = false
            while waitedMs < 120_000 {
                authLock.lock()
                let cancelled = authCancelled
                authLock.unlock()
                if cancelled { return }

                var pfd = pollfd(fd: rawServerFD, events: Int16(POLLIN), revents: 0)
                let pollRes = poll(&pfd, 1, 250)
                if pollRes < 0 {
                    if errno == EINTR { continue }
                    return
                }
                if pollRes > 0 {
                    if (pfd.revents & Int16(POLLERR | POLLHUP | POLLNVAL)) != 0 {
                        return
                    }
                    ready = true
                    break
                }
                waitedMs += 250
            }
            guard ready else { return }

            let clientFD = accept(rawServerFD, nil, nil)
            guard clientFD >= 0 else {
                resultLock.lock()
                receiveError = SocketError.privilegedBindFailed(
                    L10n.t("接收特权端口移交连接失败", "Failed to accept privileged port handoff connection")
                )
                resultLock.unlock()
                return
            }
            defer { close(clientFD) }

            // 为移交通道设置 10 秒超时，防止对端异常卡死
            var tv = timeval(tv_sec: 10, tv_usec: 0)
            setsockopt(clientFD, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
            setsockopt(clientFD, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

            // 校验 Unix Socket 对端凭据必须为 root (uid == 0) 或当前进程自身 uid
            var peerUID: uid_t = uid_t.max
            var peerGID: gid_t = gid_t.max
            guard getpeereid(clientFD, &peerUID, &peerGID) == 0,
                  (peerUID == 0 || peerUID == geteuid()) else {
                resultLock.lock()
                receiveError = SocketError.privilegedBindFailed(
                    L10n.t("拒绝来自未授权进程的连接请求", "Rejected handoff connection from unauthorized process")
                )
                resultLock.unlock()
                return
            }

            for _ in 0..<requests.count {
                do {
                    let (port, fd, errVal) = try receiveFD(unixFD: clientFD)
                    if fd >= 0 {
                        var yes: Int32 = 1
                        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))
                        resultLock.lock()
                        receivedFDs[port] = fd
                        resultLock.unlock()
                    } else {
                        resultLock.lock()
                        receiveError = SocketError.bindFailed(port: port, errnoValue: errVal)
                        resultLock.unlock()
                    }
                } catch {
                    resultLock.lock()
                    receiveError = error
                    resultLock.unlock()
                    break
                }
            }

            var ack: UInt8 = 1
            _ = send(clientFD, &ack, 1, 0)
        }

        // 超时看门狗：125 秒后强制终止未完成的 osascript 子进程
        var timedOut = false
        let timeoutWork = DispatchWorkItem {
            if process.isRunning {
                resultLock.lock()
                timedOut = true
                resultLock.unlock()
                process.terminate()
                SocketHelpers.shutdownOnly(rawServerFD)
            }
        }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 125.0, execute: timeoutWork)

        do {
            try process.run()
        } catch {
            timeoutWork.cancel()
            SocketHelpers.shutdownOnly(rawServerFD)
            group.wait()
            throw SocketError.privilegedBindFailed(
                L10n.t("无法拉起系统管理员授权框：\(error.localizedDescription)", "Failed to launch administrator authorization prompt: \(error.localizedDescription)")
            )
        }

        process.waitUntilExit()
        timeoutWork.cancel()

        // 唤醒并等待后台接收线程结束后，再读取结果（杜绝任何并发访问与 double-close）
        SocketHelpers.shutdownOnly(rawServerFD)
        group.wait()

        resultLock.lock()
        let fds = receivedFDs
        let recvErr = receiveError
        let didTimeOut = timedOut
        resultLock.unlock()

        authLock.lock()
        let wasCancelled = authCancelled
        authLock.unlock()

        if wasCancelled {
            for fd in fds.values { SocketHelpers.closeQuietly(fd) }
            throw SocketError.privilegedBindFailed(L10n.t("已取消服务启动。", "Server startup cancelled."))
        }

        if didTimeOut {
            for fd in fds.values { SocketHelpers.closeQuietly(fd) }
            throw SocketError.privilegedBindFailed(
                L10n.t("等待管理员授权超时（120 秒），请重试或改用 1024 以上端口。", "Administrator authorization timed out (120s). Please try again or use a port above 1024.")
            )
        }

        if process.terminationStatus != 0 {
            for fd in fds.values { SocketHelpers.closeQuietly(fd) }
            let errData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
            let errStr = String(data: errData, encoding: .utf8) ?? ""
            if errStr.contains("-128") || errStr.lowercased().contains("cancel") {
                throw SocketError.privilegedBindFailed(
                    L10n.t(
                        "已取消管理员授权。你也可以将端口修改为 1024 以上（如 2121 / 2222）以无需授权直接启动。",
                        "Administrator authorization was cancelled. You can also switch to ports above 1024 (e.g. 2121 / 2222) to start without elevation."
                    )
                )
            }
            throw SocketError.privilegedBindFailed(
                L10n.t(
                    "特权端口授权失败：\(errStr.trimmingCharacters(in: .whitespacesAndNewlines))",
                    "Privileged port authorization failed: \(errStr.trimmingCharacters(in: .whitespacesAndNewlines))"
                )
            )
        }

        if let err = recvErr {
            for fd in fds.values { SocketHelpers.closeQuietly(fd) }
            throw err
        }

        guard fds.count == requests.count else {
            for fd in fds.values { SocketHelpers.closeQuietly(fd) }
            throw SocketError.privilegedBindFailed(
                L10n.t("未能完整接收到所有特权端口句柄，请重试。", "Failed to receive all privileged port sockets. Please try again.")
            )
        }

        return fds
    }

    private static func alignCmsg(_ len: Int) -> Int {
        let align = MemoryLayout<Int32>.size
        return (len + align - 1) & ~(align - 1)
    }

    private static func receiveFD(unixFD: Int32) throws -> (port: UInt16, fd: Int32, errnoValue: Int32) {
        var payload = [UInt8](repeating: 0, count: 7)
        let cmsgHeaderSize = alignCmsg(MemoryLayout<cmsghdr>.size)
        let cmsgDataSize = MemoryLayout<Int32>.size
        let cmsgSpace = cmsgHeaderSize + alignCmsg(cmsgDataSize)
        var controlBuf = [UInt8](repeating: 0, count: cmsgSpace)

        var receivedFD: Int32 = -1
        let n: ssize_t = payload.withUnsafeMutableBytes { payloadPtr in
            var iov = iovec(iov_base: payloadPtr.baseAddress, iov_len: payloadPtr.count)
            return controlBuf.withUnsafeMutableBytes { ctrlPtr in
                var msg = msghdr()
                msg.msg_iov = withUnsafeMutablePointer(to: &iov) { $0 }
                msg.msg_iovlen = 1
                msg.msg_control = ctrlPtr.baseAddress
                msg.msg_controllen = socklen_t(cmsgSpace)

                let r = recvmsg(unixFD, &msg, 0)
                if r > 0 && msg.msg_controllen >= socklen_t(cmsgHeaderSize + cmsgDataSize) {
                    let hdr = ctrlPtr.load(fromByteOffset: 0, as: cmsghdr.self)
                    if hdr.cmsg_level == SOL_SOCKET && hdr.cmsg_type == SCM_RIGHTS {
                        receivedFD = ctrlPtr.load(fromByteOffset: cmsgHeaderSize, as: Int32.self)
                    }
                }
                return r
            }
        }

        guard n == 7 else {
            throw SocketError.privilegedBindFailed(L10n.t("特权端口移交协议读取异常", "Failed to read privileged port handoff protocol payload"))
        }

        let port = (UInt16(payload[0]) << 8) | UInt16(payload[1])
        let errU32 = (UInt32(payload[2]) << 24)
            | (UInt32(payload[3]) << 16)
            | (UInt32(payload[4]) << 8)
            | UInt32(payload[5])
        let errVal = Int32(bitPattern: errU32)
        let hasFD = payload[6] == 1
        return (port, hasFD ? receivedFD : -1, errVal)
    }

    private static func shellEscape(_ str: String) -> String {
        "'" + str.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
