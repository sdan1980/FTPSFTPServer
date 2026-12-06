import Foundation
import Darwin

public enum SocketError: LocalizedError {
    case bindFailed(port: UInt16, errnoValue: Int32)
    case privilegedBindFailed(String)
    case disconnected
    case timeout
    case lineTooLong
    case invalidAddress(String)

    public var errorDescription: String? {
        switch self {
        case .bindFailed(let port, let err):
            if err == EADDRINUSE {
                if port == 22 {
                    return L10n.t(
                        "端口 22 已被占用（通常是系统「远程登录/SSH」正在使用）。请关闭系统远程登录，或改用其他端口（如 2222）。",
                        "Port 22 is already in use (usually by macOS Remote Login / SSH). Disable Remote Login in System Settings, or use another port such as 2222."
                    )
                }
                return L10n.t(
                    "端口 \(port) 已被其他程序占用，请更换端口后重试。",
                    "Port \(port) is already in use by another process. Please choose a different port and try again."
                )
            }
            if err == EACCES {
                return L10n.t(
                    "绑定端口 \(port) 权限不足（需要管理员授权或改用 1024 以上端口）。",
                    "Insufficient privileges to bind port \(port). Administrator authorization is required, or use a port above 1024."
                )
            }
            return L10n.t(
                "绑定端口 \(port) 失败：\(String(cString: strerror(err))) (errno=\(err))",
                "Failed to bind port \(port): \(String(cString: strerror(err))) (errno=\(err))"
            )
        case .privilegedBindFailed(let msg):
            return msg
        case .disconnected:
            return L10n.t("连接已断开", "Connection closed")
        case .timeout:
            return L10n.t("网络读取超时", "Network read timed out")
        case .lineTooLong:
            return L10n.t("客户端命令行过长", "Client command line exceeded maximum length")
        case .invalidAddress(let addr):
            return L10n.t("无效的绑定地址：\(addr)", "Invalid bind address: \(addr)")
        }
    }
}

public enum SocketHelpers {
    public static func ignoreSIGPIPE() {
        signal(SIGPIPE, SIG_IGN)
    }

    public static func configureClientSocket(_ fd: Int32, timeoutSeconds: Int = 300) {
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &yes, socklen_t(MemoryLayout<Int32>.size))

        var tv = timeval(tv_sec: timeoutSeconds, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
    }

    public static func bindTCPListener(host: String, port: UInt16, backlog: Int32 = 128) throws -> (fd: Int32, actualPort: UInt16) {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw SocketError.bindFailed(port: port, errnoValue: errno)
        }

        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian

        if host.isEmpty || host == "0.0.0.0" {
            addr.sin_addr = in_addr(s_addr: INADDR_ANY.bigEndian)
        } else {
            var ip = in_addr()
            guard inet_pton(AF_INET, host, &ip) == 1 else {
                close(fd)
                throw SocketError.invalidAddress(host)
            }
            addr.sin_addr = ip
        }

        let bindRes = withUnsafePointer(to: &addr) { ptr -> Int32 in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { saPtr in
                bind(fd, saPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindRes == 0 else {
            let err = errno
            close(fd)
            throw SocketError.bindFailed(port: port, errnoValue: err)
        }

        guard listen(fd, backlog) == 0 else {
            let err = errno
            close(fd)
            throw SocketError.bindFailed(port: port, errnoValue: err)
        }

        var boundAddr = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        let gotName = withUnsafeMutablePointer(to: &boundAddr) { ptr -> Int32 in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { saPtr in
                getsockname(fd, saPtr, &len)
            }
        }
        let actualPort = gotName == 0 ? UInt16(bigEndian: boundAddr.sin_port) : port
        return (fd, actualPort)
    }

    public static func getLocalIPv4Address(fd: Int32) -> String? {
        var addr = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        let res = withUnsafeMutablePointer(to: &addr) { ptr -> Int32 in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { saPtr in
                getsockname(fd, saPtr, &len)
            }
        }
        guard res == 0 else { return nil }
        var buf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
        guard inet_ntop(AF_INET, &addr.sin_addr, &buf, socklen_t(INET_ADDRSTRLEN)) != nil else {
            return nil
        }
        return String(cString: buf)
    }

    public static func getPeerIPv4Address(fd: Int32) -> String? {
        var addr = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        let res = withUnsafeMutablePointer(to: &addr) { ptr -> Int32 in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { saPtr in
                getpeername(fd, saPtr, &len)
            }
        }
        guard res == 0 else { return nil }
        var buf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
        guard inet_ntop(AF_INET, &addr.sin_addr, &buf, socklen_t(INET_ADDRSTRLEN)) != nil else {
            return nil
        }
        return String(cString: buf)
    }

    public static func getPeerAddress(fd: Int32) -> String {
        var addr = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        let res = withUnsafeMutablePointer(to: &addr) { ptr -> Int32 in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { saPtr in
                getpeername(fd, saPtr, &len)
            }
        }
        guard res == 0 else { return L10n.t("未知", "Unknown") }
        var buf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
        guard inet_ntop(AF_INET, &addr.sin_addr, &buf, socklen_t(INET_ADDRSTRLEN)) != nil else {
            return L10n.t("未知", "Unknown")
        }
        let ip = String(cString: buf)
        let port = UInt16(bigEndian: addr.sin_port)
        return "\(ip):\(port)"
    }

    public static func writeAll(fd: Int32, data: Data) throws {
        try data.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return }
            var total = 0
            while total < data.count {
                let n = Darwin.send(fd, base.advanced(by: total), data.count - total, 0)
                if n < 0 {
                    if errno == EINTR { continue }
                    throw SocketError.disconnected
                }
                if n == 0 {
                    throw SocketError.disconnected
                }
                total += n
            }
        }
    }

    public static func readExact(fd: Int32, count: Int) throws -> Data {
        if count == 0 { return Data() }
        var buffer = Data(count: count)
        var total = 0
        try buffer.withUnsafeMutableBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return }
            while total < count {
                let n = Darwin.recv(fd, base.advanced(by: total), count - total, 0)
                if n < 0 {
                    if errno == EINTR { continue }
                    if errno == EAGAIN || errno == EWOULDBLOCK {
                        throw SocketError.timeout
                    }
                    throw SocketError.disconnected
                }
                if n == 0 {
                    throw SocketError.disconnected
                }
                total += n
            }
        }
        return buffer
    }

    public static func readLineCRLF(fd: Int32, maxLength: Int = 4096) throws -> String? {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(128)
        var ch: UInt8 = 0
        var sawNewline = false
        while bytes.count <= maxLength {
            let n = Darwin.recv(fd, &ch, 1, 0)
            if n < 0 {
                if errno == EINTR { continue }
                if errno == EAGAIN || errno == EWOULDBLOCK {
                    throw SocketError.timeout
                }
                return nil
            }
            if n == 0 {
                if bytes.isEmpty { return nil }
                sawNewline = true
                break
            }
            if ch == 0x0A { // '\n'
                sawNewline = true
                break
            }
            if ch != 0x0D { // ignore '\r'
                if bytes.count >= maxLength {
                    throw SocketError.lineTooLong
                }
                bytes.append(ch)
            }
        }
        guard sawNewline else {
            throw SocketError.lineTooLong
        }
        return String(bytes: bytes, encoding: .utf8) ?? String(bytes: bytes, encoding: .isoLatin1) ?? ""
    }

    /// 仅调用 shutdown 唤醒阻塞中的读写线程，不释放 FD 号，避免跨线程 double-close
    public static func shutdownOnly(_ fd: Int32) {
        if fd >= 0 {
            shutdown(fd, SHUT_RDWR)
        }
    }

    public static func closeQuietly(_ fd: Int32) {
        if fd >= 0 {
            shutdown(fd, SHUT_RDWR)
            close(fd)
        }
    }

    /// 带超时的非阻塞 TCP connect（避免阻塞 connect 默认 75s 卡死线程）
    public static func connectWithTimeout(host: String, port: UInt16, timeoutMs: Int32 = 10_000) -> Int32? {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        guard inet_pton(AF_INET, host, &addr.sin_addr) == 1 else {
            close(fd)
            return nil
        }

        let origFlags = fcntl(fd, F_GETFL, 0)
        if origFlags < 0 || fcntl(fd, F_SETFL, origFlags | O_NONBLOCK) < 0 {
            close(fd)
            return nil
        }

        let res = withUnsafePointer(to: &addr) { ptr -> Int32 in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { saPtr in
                connect(fd, saPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }

        if res != 0 {
            if errno != EINPROGRESS {
                close(fd)
                return nil
            }
            let deadline = ProcessInfo.processInfo.systemUptime + Double(timeoutMs) / 1000.0
            var ready = false
            while true {
                let remainingMs = Int32(max(0, (deadline - ProcessInfo.processInfo.systemUptime) * 1000.0))
                if remainingMs <= 0 { break }
                var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                let pr = poll(&pfd, 1, remainingMs)
                if pr < 0 {
                    if errno == EINTR { continue }
                    break
                }
                if pr > 0 {
                    ready = true
                }
                break
            }
            guard ready else {
                close(fd)
                return nil
            }
            var soError: Int32 = 0
            var errLen = socklen_t(MemoryLayout<Int32>.size)
            guard getsockopt(fd, SOL_SOCKET, SO_ERROR, &soError, &errLen) == 0, soError == 0 else {
                close(fd)
                return nil
            }
        }

        // 恢复阻塞模式
        _ = fcntl(fd, F_SETFL, origFlags)
        return fd
    }
}

/// FTP 与 SFTP 共用的 TCP 监听接收循环（带分段 poll 退避、连接上限槽位与同步等待关闭）
final class TCPAcceptLoop {
    private let listenerFD: Int32
    private let protocolTag: String
    private let maxConnections: Int
    private let logHandler: (LogLevel, String, String) -> Void
    private let onAccept: (Int32, @escaping () -> Void) -> Void
    private let onLimitReached: ((Int32) -> Void)?

    private let acceptQueue: DispatchQueue
    private let loopExitGroup = DispatchGroup()
    private let stateLock = NSLock()
    private var isStarted = false
    private var isStopped = false
    private var listenerClosed = false
    private var activeSessionCount = 0

    init(
        listenerFD: Int32,
        protocolTag: String,
        queueLabel: String,
        maxConnections: Int,
        logHandler: @escaping (LogLevel, String, String) -> Void,
        onLimitReached: ((Int32) -> Void)? = nil,
        onAccept: @escaping (Int32, @escaping () -> Void) -> Void
    ) {
        self.listenerFD = listenerFD
        self.protocolTag = protocolTag
        self.acceptQueue = DispatchQueue(label: queueLabel)
        self.maxConnections = max(1, maxConnections)
        self.logHandler = logHandler
        self.onLimitReached = onLimitReached
        self.onAccept = onAccept
    }

    func start() {
        stateLock.lock()
        guard !isStarted, !isStopped else {
            stateLock.unlock()
            return
        }
        isStarted = true
        stateLock.unlock()

        loopExitGroup.enter()
        acceptQueue.async { [weak self] in
            defer { self?.loopExitGroup.leave() }
            self?.runLoop()
        }
    }

    func stop() {
        stateLock.lock()
        let wasStarted = isStarted
        if isStopped {
            stateLock.unlock()
            if wasStarted {
                _ = loopExitGroup.wait(timeout: .now() + 1.0)
            }
            return
        }
        isStopped = true
        stateLock.unlock()

        // 唤醒 poll/accept；若尚未 start 则直接关闭，若已 start 则等待监听循环安全退出并关闭 FD
        SocketHelpers.shutdownOnly(listenerFD)
        if wasStarted {
            _ = loopExitGroup.wait(timeout: .now() + 1.0)
        } else {
            closeListenerOnce()
        }
    }

    private func closeListenerOnce() {
        stateLock.lock()
        let shouldClose = !listenerClosed
        listenerClosed = true
        stateLock.unlock()
        if shouldClose {
            SocketHelpers.closeQuietly(listenerFD)
        }
    }

    private func shouldStop() -> Bool {
        stateLock.lock()
        let v = isStopped
        stateLock.unlock()
        return v
    }

    private func tryAcquireSlot() -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        if activeSessionCount >= maxConnections {
            return false
        }
        activeSessionCount += 1
        return true
    }

    private func releaseSlot() {
        stateLock.lock()
        activeSessionCount = max(0, activeSessionCount - 1)
        stateLock.unlock()
    }

    private func runLoop() {
        defer { closeListenerOnce() }
        while !shouldStop() {
            var pfd = pollfd(fd: listenerFD, events: Int16(POLLIN), revents: 0)
            let pr = poll(&pfd, 1, 100)
            if pr < 0 {
                if errno == EINTR { continue }
                if shouldStop() { break }
                logHandler(.error, protocolTag, L10n.t("监听 poll 异常 (errno=\(errno))，退出监听循环", "Listener poll error (errno=\(errno)); exiting accept loop"))
                break
            }
            if pr == 0 {
                continue
            }
            if (pfd.revents & Int16(POLLNVAL | POLLERR | POLLHUP)) != 0 {
                if !shouldStop() {
                    logHandler(.warning, protocolTag, L10n.t("监听 Socket 状态异常，停止接收新连接", "Listener socket in abnormal state; stopping accept loop"))
                }
                break
            }

            var clientAddr = sockaddr_in()
            var len = socklen_t(MemoryLayout<sockaddr_in>.size)
            let clientFD = withUnsafeMutablePointer(to: &clientAddr) { ptr -> Int32 in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { saPtr in
                    accept(listenerFD, saPtr, &len)
                }
            }
            if clientFD < 0 {
                let err = errno
                if err == EINTR || err == ECONNABORTED || err == EAGAIN { continue }
                if shouldStop() { break }
                if err == EMFILE || err == ENFILE || err == ENOBUFS || err == ENOMEM {
                    logHandler(.warning, protocolTag, L10n.t("系统句柄或内存紧张 (errno=\(err))，暂缓接收新连接", "System descriptor or memory pressure (errno=\(err)); throttling accepts"))
                    Thread.sleep(forTimeInterval: 0.1)
                    continue
                }
                logHandler(.error, protocolTag, L10n.t("accept 发生不可恢复错误 (errno=\(err))，退出监听", "Unrecoverable accept error (errno=\(err)); exiting listener"))
                break
            }

            guard tryAcquireSlot() else {
                let peer = SocketHelpers.getPeerAddress(fd: clientFD)
                logHandler(.warning, protocolTag, L10n.t("并发连接已达上限(\(maxConnections))，拒绝来自 \(peer) 的连接", "Connection limit reached (\(maxConnections)); rejected \(peer)"))
                onLimitReached?(clientFD)
                SocketHelpers.closeQuietly(clientFD)
                continue
            }

            SocketHelpers.configureClientSocket(clientFD, timeoutSeconds: 300)
            onAccept(clientFD) { [weak self] in
                self?.releaseSlot()
            }
        }
    }
}
