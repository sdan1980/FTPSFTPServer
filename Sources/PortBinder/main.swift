import Foundation
import Darwin

/// PortBinder: 极轻量瞬时提权辅助工具。
/// 用法: PortBinder <unix_socket_path> <host:port> [host:port ...]
/// 仅负责绑定特权端口（如 21 / 22），通过 SCM_RIGHTS 将监听中的 Socket FD 移交给主进程后立刻退出。
/// 主进程始终以普通用户权限运行文件服务，崩溃或退出时内核自动释放端口，无后台残留。

private func fail(_ message: String, code: Int32 = 1) -> Never {
    if let data = (message + "\n").data(using: .utf8) {
        FileHandle.standardError.write(data)
    }
    exit(code)
}

private func bindTCPListener(host: String, port: UInt16) -> (fd: Int32, errnoValue: Int32) {
    let fd = socket(AF_INET, SOCK_STREAM, 0)
    if fd < 0 {
        return (-1, errno)
    }

    var yes: Int32 = 1
    setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))

    var addr = sockaddr_in()
    addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    addr.sin_family = sa_family_t(AF_INET)
    addr.sin_port = port.bigEndian

    if host.isEmpty || host == "0.0.0.0" {
        addr.sin_addr = in_addr(s_addr: INADDR_ANY.bigEndian)
    } else {
        var ip = in_addr()
        if inet_pton(AF_INET, host, &ip) != 1 {
            close(fd)
            return (-1, EINVAL)
        }
        addr.sin_addr = ip
    }

    let bindRes = withUnsafePointer(to: &addr) { ptr -> Int32 in
        ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { saPtr in
            bind(fd, saPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
        }
    }
    if bindRes != 0 {
        let err = errno
        close(fd)
        return (-1, err)
    }

    if listen(fd, 128) != 0 {
        let err = errno
        close(fd)
        return (-1, err)
    }

    return (fd, 0)
}

private func connectUnixSocket(path: String) -> Int32 {
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    if fd < 0 {
        fail("Failed to create Unix socket: errno=\(errno)")
    }

    var addr = sockaddr_un()
    addr.sun_family = sa_family_t(AF_UNIX)
    let pathBytes = Array(path.utf8)
    let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
    if pathBytes.count >= maxLen {
        close(fd)
        fail("Unix socket path too long")
    }
    withUnsafeMutableBytes(of: &addr.sun_path) { buf in
        buf.initializeMemory(as: UInt8.self, repeating: 0)
        for (i, b) in pathBytes.enumerated() {
            buf[i] = b
        }
    }

    let res = withUnsafePointer(to: &addr) { ptr -> Int32 in
        ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { saPtr in
            connect(fd, saPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
        }
    }
    if res != 0 {
        let err = errno
        close(fd)
        fail("Failed to connect to parent Unix socket: errno=\(err)")
    }

    // 强制设置 5 秒收发超时，避免主进程异常退出后残留孤儿 root 进程
    var yes: Int32 = 1
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))
    var tv = timeval(tv_sec: 5, tv_usec: 0)
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
    setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
    return fd
}

private func alignCmsg(_ len: Int) -> Int {
    let align = MemoryLayout<Int32>.size
    return (len + align - 1) & ~(align - 1)
}

private func sendFD(unixFD: Int32, fdToSend: Int32, port: UInt16, errnoValue: Int32) {
    // 载荷: [UInt16 port (BE), Int32 errno (BE), UInt8 hasFD]
    var payload = [UInt8](repeating: 0, count: 7)
    payload[0] = UInt8((port >> 8) & 0xFF)
    payload[1] = UInt8(port & 0xFF)
    let errBE = UInt32(bitPattern: errnoValue).bigEndian
    withUnsafeBytes(of: errBE) { bytes in
        payload[2] = bytes[0]
        payload[3] = bytes[1]
        payload[4] = bytes[2]
        payload[5] = bytes[3]
    }
    payload[6] = fdToSend >= 0 ? 1 : 0

    let cmsgHeaderSize = alignCmsg(MemoryLayout<cmsghdr>.size)
    let cmsgDataSize = MemoryLayout<Int32>.size
    let cmsgSpace = cmsgHeaderSize + alignCmsg(cmsgDataSize)
    var controlBuf = [UInt8](repeating: 0, count: cmsgSpace)

    let sent: ssize_t = payload.withUnsafeMutableBytes { payloadPtr in
        var iov = iovec(iov_base: payloadPtr.baseAddress, iov_len: payloadPtr.count)
        return controlBuf.withUnsafeMutableBytes { ctrlPtr in
            var msg = msghdr()
            msg.msg_iov = withUnsafeMutablePointer(to: &iov) { $0 }
            msg.msg_iovlen = 1

            if fdToSend >= 0 {
                msg.msg_control = ctrlPtr.baseAddress
                msg.msg_controllen = socklen_t(cmsgSpace)
                var hdr = cmsghdr()
                hdr.cmsg_len = socklen_t(cmsgHeaderSize + cmsgDataSize)
                hdr.cmsg_level = SOL_SOCKET
                hdr.cmsg_type = SCM_RIGHTS
                ctrlPtr.storeBytes(of: hdr, toByteOffset: 0, as: cmsghdr.self)
                ctrlPtr.storeBytes(of: fdToSend, toByteOffset: cmsgHeaderSize, as: Int32.self)
            }

            return sendmsg(unixFD, &msg, 0)
        }
    }

    if sent < 0 {
        fail("Failed to send socket FD: errno=\(errno)")
    }
}

// MARK: - Main Entry
let args = CommandLine.arguments
guard args.count >= 3 else {
    fail("Usage: PortBinder <unix_socket_path> <host:port> [...]")
}

let unixPath = args[1]
let specs = Array(args[2...])

let unixFD = connectUnixSocket(path: unixPath)
defer { close(unixFD) }

for spec in specs {
    guard let lastColon = spec.lastIndex(of: ":") else {
        fail("Invalid bind spec: \(spec)")
    }
    let host = String(spec[..<lastColon])
    let portStr = String(spec[spec.index(after: lastColon)...])
    guard let port = UInt16(portStr) else {
        fail("Invalid port: \(portStr)")
    }

    let (boundFD, errVal) = bindTCPListener(host: host, port: port)
    sendFD(unixFD: unixFD, fdToSend: boundFD, port: port, errnoValue: errVal)
    if boundFD >= 0 {
        close(boundFD)
    }
}

// 等待主进程接收完毕后关闭连接
var ack: UInt8 = 0
_ = recv(unixFD, &ack, 1, 0)
exit(0)
