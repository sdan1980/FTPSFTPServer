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
        // 1. .app 包内同级可执行目录（Contents/MacOS/PortBinder）
        if let execURL = Bundle.main.executableURL {
            let candidate = execURL.deletingLastPathComponent().appendingPathComponent("PortBinder").path
            if fm.isExecutableFile(atPath: candidate) {
                return candidate
            }
        }
        // 2. swift run / 命令行构建同级目录（.build/debug/PortBinder）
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
                "未找到特权端口绑定助手 PortBinder。请改用 1024 以上端口（如 2121 / 2222），或重新构建完整应用包。"
            )
        }

        let socketPath = "/tmp/ftpsftp-bind-\(UUID().uuidString.prefix(12)).sock"
        unlink(socketPath)

        let serverUnixFD = socket(AF_UNIX, SOCK_STREAM, 0)
        guard serverUnixFD >= 0 else {
            throw SocketError.privilegedBindFailed("无法创建本地移交通道 (errno=\(errno))")
        }
        defer {
            close(serverUnixFD)
            unlink(socketPath)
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
                bind(serverUnixFD, saPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bindRes == 0, listen(serverUnixFD, 1) == 0 else {
            throw SocketError.privilegedBindFailed("本地移交通道初始化失败 (errno=\(errno))")
        }
        chmod(socketPath, 0o777)

        // 构造单次 osascript 管理员授权命令
        let escapedHelper = shellEscape(helperPath)
        let escapedSock = shellEscape(socketPath)
        let specArgs = requests.map { shellEscape("\($0.host):\($0.port)") }.joined(separator: " ")
        let shellCmd = "\(escapedHelper) \(escapedSock) \(specArgs)"
        let appleScriptEscaped = shellCmd
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        let portListText = requests.map { "\($0.port)" }.joined(separator: "、")
        let appleScript = "do shell script \"\(appleScriptEscaped)\" with prompt \"FTP & SFTP Server 需要管理员授权以监听默认端口（\(portListText)）。文件服务本身仍将以当前普通用户权限运行。\" with administrator privileges"

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", appleScript]
        let stderrPipe = Pipe()
        process.standardError = stderrPipe
        process.standardOutput = Pipe()

        // 在后台异步等待 accept 并接收所有 FD
        let group = DispatchGroup()
        var receivedFDs: [UInt16: Int32] = [:]
        var receiveError: Error?

        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            defer { group.leave() }

            // 等待 Helper 连接（最长 120 秒等待用户输入管理员密码/Touch ID）
            var pfd = pollfd(fd: serverUnixFD, events: Int16(POLLIN), revents: 0)
            let pollRes = poll(&pfd, 1, 120_000)
            guard pollRes > 0 else {
                return
            }

            let clientFD = accept(serverUnixFD, nil, nil)
            guard clientFD >= 0 else {
                receiveError = SocketError.privilegedBindFailed("接收特权端口移交连接失败")
                return
            }
            defer { close(clientFD) }

            for _ in 0..<requests.count {
                do {
                    let (port, fd, errVal) = try receiveFD(unixFD: clientFD)
                    if fd >= 0 {
                        var yes: Int32 = 1
                        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))
                        receivedFDs[port] = fd
                    } else {
                        receiveError = SocketError.bindFailed(port: port, errnoValue: errVal)
                    }
                } catch {
                    receiveError = error
                    break
                }
            }

            var ack: UInt8 = 1
            _ = send(clientFD, &ack, 1, 0)
        }

        do {
            try process.run()
        } catch {
            close(serverUnixFD)
            throw SocketError.privilegedBindFailed("无法拉起系统管理员授权框：\(error.localizedDescription)")
        }

        process.waitUntilExit()
        if process.terminationStatus != 0 {
            // 如果用户取消了授权弹窗，关闭 serverUnixFD 唤醒 poll
            shutdown(serverUnixFD, SHUT_RDWR)
            close(serverUnixFD)
            group.wait()
            for fd in receivedFDs.values {
                SocketHelpers.closeQuietly(fd)
            }
            let errData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
            let errStr = String(data: errData, encoding: .utf8) ?? ""
            if errStr.contains("-128") || errStr.lowercased().contains("cancel") {
                throw SocketError.privilegedBindFailed("已取消管理员授权。你也可以将端口修改为 1024 以上（如 2121 / 2222）以无需授权直接启动。")
            }
            throw SocketError.privilegedBindFailed("特权端口授权失败：\(errStr.trimmingCharacters(in: .whitespacesAndNewlines))")
        }

        group.wait()

        if let err = receiveError {
            for fd in receivedFDs.values {
                SocketHelpers.closeQuietly(fd)
            }
            throw err
        }

        guard receivedFDs.count == requests.count else {
            for fd in receivedFDs.values {
                SocketHelpers.closeQuietly(fd)
            }
            throw SocketError.privilegedBindFailed("未能完整接收到所有特权端口句柄，请重试。")
        }

        return receivedFDs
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
            throw SocketError.privilegedBindFailed("特权端口移交协议读取异常")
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
