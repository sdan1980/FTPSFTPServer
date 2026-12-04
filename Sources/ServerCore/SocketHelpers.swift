import Foundation
import Darwin

public enum SocketError: LocalizedError {
    case bindFailed(port: UInt16, errnoValue: Int32)
    case privilegedBindFailed(String)
    case disconnected
    case timeout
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

    public static func writeAll(fd: Int32, bytes: UnsafeRawPointer, count: Int) throws {
        var total = 0
        while total < count {
            let n = Darwin.send(fd, bytes.advanced(by: total), count - total, 0)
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
        while bytes.count < maxLength {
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
                break
            }
            if ch == 0x0A { // '\n'
                break
            }
            if ch != 0x0D { // ignore '\r'
                bytes.append(ch)
            }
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
            var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
            let pr = poll(&pfd, 1, timeoutMs)
            guard pr > 0 else {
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
