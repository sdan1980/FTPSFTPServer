import Foundation
import ServerCore

private var passed = 0
private var failed = 0

private func expect(_ condition: Bool, _ message: String) {
    if condition {
        passed += 1
        print("  [PASS] \(message)")
    } else {
        failed += 1
        print("  [FAIL] \(message)")
    }
}

private func runProcess(_ executable: String, args: [String]) -> (exitCode: Int32, stdout: String, stderr: String) {
    let proc = Process()
    proc.executableURL = URL(fileURLWithPath: executable)
    proc.arguments = args
    let outPipe = Pipe()
    let errPipe = Pipe()
    proc.standardOutput = outPipe
    proc.standardError = errPipe
    do {
        try proc.run()
        proc.waitUntilExit()
    } catch {
        return (-1, "", error.localizedDescription)
    }
    let outStr = String(data: outPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
    let errStr = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
    return (proc.terminationStatus, outStr, errStr)
}

SocketHelpers.ignoreSIGPIPE()

let tempRoot = FileManager.default.temporaryDirectory
    .appendingPathComponent("FTPSFTPServerSelfTest-\(UUID().uuidString)", isDirectory: true)
try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true, attributes: nil)
defer { try? FileManager.default.removeItem(at: tempRoot) }

try "Hello FTP & SFTP World!".write(
    to: tempRoot.appendingPathComponent("hello.txt"),
    atomically: true,
    encoding: .utf8
)

print("=== 1. 目录沙盒与权限越权测试 ===")
do {
    let jail = try FileSystemJail(rootDirectory: tempRoot.path, permission: .readOnly)
    let ok = jail.resolve("hello.txt")
    expect(ok?.virtualPath == "/hello.txt", "普通文件解析正常")

    let traversal = jail.resolve("../../../../etc/passwd")
    expect(traversal != nil && traversal!.realURL.path.hasPrefix(jail.rootRealPath), "阻止 ../ 路径穿越到系统目录")

    let escapeLink = tempRoot.appendingPathComponent("evil_link")
    try FileManager.default.createSymbolicLink(atPath: escapeLink.path, withDestinationPath: "/etc/hosts")
    expect(jail.resolve("evil_link") == nil, "拦截指向共享目录外的软链接逃逸")

    // P0-3: 悬空软链接拦截与 NUL 路径拦截
    let danglingLink = tempRoot.appendingPathComponent("dangling_escape")
    try FileManager.default.createSymbolicLink(
        atPath: danglingLink.path,
        withDestinationPath: "/tmp/ftpsftp_should_never_exist_\(UUID().uuidString).txt"
    )
    expect(jail.resolve("dangling_escape") == nil, "[P0-3] 拦截指向目录外的悬空软链接（防越权创建）")
    expect(jail.resolve("bad\0name") == nil, "[P0-3] 拦截含 NUL 字节的畸形路径")

    // P0-3: 严格区分删文件(unlink)与删空目录(rmdir)，禁止误删非空目录
    let rwJailCheck = try FileSystemJail(rootDirectory: tempRoot.path, permission: .readWrite)
    let nonEmptyDir = tempRoot.appendingPathComponent("keep_folder", isDirectory: true)
    try FileManager.default.createDirectory(at: nonEmptyDir, withIntermediateDirectories: true, attributes: nil)
    let innerFile = nonEmptyDir.appendingPathComponent("important.txt")
    try "do not delete".write(to: innerFile, atomically: true, encoding: .utf8)

    var blockedDeleteDirAsFile = false
    do {
        try rwJailCheck.removeFileOnly(at: nonEmptyDir)
    } catch JailRemovalError.isDirectory {
        blockedDeleteDirAsFile = true
    } catch {}
    expect(blockedDeleteDirAsFile, "[P0-3] removeFileOnly 拒绝删除目录")

    var blockedRemoveNonEmpty = false
    do {
        try rwJailCheck.removeEmptyDirectoryOnly(at: nonEmptyDir)
    } catch JailRemovalError.notEmpty {
        blockedRemoveNonEmpty = true
    } catch {}
    expect(blockedRemoveNonEmpty && FileManager.default.fileExists(atPath: innerFile.path), "[P0-3] removeEmptyDirectoryOnly 拒绝误删非空目录且内部文件完好")

    try rwJailCheck.removeFileOnly(at: innerFile)
    try rwJailCheck.removeEmptyDirectoryOnly(at: nonEmptyDir)
    expect(!FileManager.default.fileExists(atPath: nonEmptyDir.path), "[P0-3] 删除内部文件后可正常删除空目录")

    expect(!jail.canWrite(targetExists: false) && !jail.canDeleteOrRename, "只读模式禁止写入与删除")

    let uploadJail = try FileSystemJail(rootDirectory: tempRoot.path, permission: .uploadOnly)
    expect(uploadJail.canWrite(targetExists: false) && !uploadJail.canWrite(targetExists: true) && !uploadJail.canDeleteOrRename, "仅上传模式允许新建，禁止覆盖与删除")

    let rwJail = try FileSystemJail(rootDirectory: tempRoot.path, permission: .readWrite)
    expect(rwJail.canWrite(targetExists: true) && rwJail.canDeleteOrRename, "完全读写模式允许覆盖与删除")
}

print("\n=== 2. 多网卡枚举测试 ===")
do {
    let ifaces = NetworkInterfaceMonitor.enumerateInterfaces()
    print("  检测到 \(ifaces.count) 个活跃网卡：" + ifaces.map { $0.label }.joined(separator: ", "))
    expect(true, "网卡枚举运行正常")
}

print("\n=== 3. FTP 真实客户端 (curl) 下载/上传/只读拦截测试 ===")
do {
    let (listenerFD, port) = try SocketHelpers.bindTCPListener(host: "127.0.0.1", port: 0)
    var cfg = ServerConfig.defaultConfig()
    cfg.rootDirectory = tempRoot.path
    cfg.permission = .readWrite
    cfg.ftpPort = port
    cfg.username = "tester"
    cfg.password = "pass1234"
    cfg.ftpPassivePortStart = 52000
    cfg.ftpPassivePortEnd = 52100

    let jail = try FileSystemJail(rootDirectory: tempRoot.path, permission: .readWrite)
    let tracker = TrafficTracker()
    let ftp = FTPServer(listenerFD: listenerFD, config: cfg, jail: jail, tracker: tracker) { _, _, _ in }
    ftp.start()
    defer { ftp.stop() }

    let dl = runProcess("/usr/bin/curl", args: [
        "-sS", "--fail",
        "-u", "tester:pass1234",
        "ftp://127.0.0.1:\(port)/hello.txt"
    ])
    expect(dl.exitCode == 0 && dl.stdout == "Hello FTP & SFTP World!", "FTP 下载文件内容完全匹配 (err=\(dl.stderr))")

    let listRes = runProcess("/usr/bin/curl", args: [
        "-sS", "--fail",
        "-u", "tester:pass1234",
        "ftp://127.0.0.1:\(port)/"
    ])
    expect(listRes.exitCode == 0 && listRes.stdout.contains("hello.txt"), "FTP LIST 列表返回正常")

    let localSrc = tempRoot.appendingPathComponent("local_src.txt")
    try "Uploaded via FTP".write(to: localSrc, atomically: true, encoding: .utf8)
    let ul = runProcess("/usr/bin/curl", args: [
        "-sS", "--fail",
        "-u", "tester:pass1234",
        "-T", localSrc.path,
        "ftp://127.0.0.1:\(port)/uploaded_ftp.txt"
    ])
    let uploadedText = (try? String(contentsOf: tempRoot.appendingPathComponent("uploaded_ftp.txt"), encoding: .utf8)) ?? ""
    expect(ul.exitCode == 0 && uploadedText == "Uploaded via FTP", "FTP 上传文件内容完全匹配 (err=\(ul.stderr))")

    let snap = tracker.sampleSnapshot()
    expect(snap.totalDownloadedBytes > 0 && snap.totalUploadedBytes > 0, "FTP 流量统计已准确计入（下载=\(snap.totalDownloadedBytes)B, 上传=\(snap.totalUploadedBytes)B）")
}

print("\n=== 4. SFTP 真实客户端 (OpenSSH sftp) 握手/下载/上传/建目录测试 ===")
do {
    let keyDir = FileManager.default.temporaryDirectory
        .appendingPathComponent("SFTPTestKey-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: keyDir, withIntermediateDirectories: true, attributes: nil)
    defer { try? FileManager.default.removeItem(at: keyDir) }

    let keyPath = keyDir.appendingPathComponent("id_ed25519").path
    let keygen = runProcess("/usr/bin/ssh-keygen", args: ["-t", "ed25519", "-N", "", "-f", keyPath, "-q"])
    expect(keygen.exitCode == 0, "生成测试 Ed25519 密钥对")
    let pubKeyText = try String(contentsOfFile: keyPath + ".pub", encoding: .utf8)

    let (listenerFD, port) = try SocketHelpers.bindTCPListener(host: "127.0.0.1", port: 0)
    var cfg = ServerConfig.defaultConfig()
    cfg.rootDirectory = tempRoot.path
    cfg.permission = .readWrite
    cfg.sftpPort = port
    cfg.username = "tester"
    cfg.password = "pass1234"
    cfg.authorizedPublicKeys = pubKeyText

    let jail = try FileSystemJail(rootDirectory: tempRoot.path, permission: .readWrite)
    let tracker = TrafficTracker()
    let sftp = SFTPServer(listenerFD: listenerFD, config: cfg, jail: jail, tracker: tracker) { level, src, msg in
        if level != .info { print("    [\(level.rawValue)][\(src)] \(msg)") }
    }
    sftp.start()
    defer { sftp.stop() }

    let gotFile = keyDir.appendingPathComponent("got_hello.txt")
    let putSrc = keyDir.appendingPathComponent("put_src.txt")
    try "Uploaded via OpenSSH SFTP!".write(to: putSrc, atomically: true, encoding: .utf8)

    let batchFile = keyDir.appendingPathComponent("batch.txt")
    let batch = """
    ls
    get hello.txt \(gotFile.path)
    put \(putSrc.path) sftp_uploaded.txt
    mkdir sub_dir
    bye
    """
    try batch.write(to: batchFile, atomically: true, encoding: .utf8)

    let res = runProcess("/usr/bin/sftp", args: [
        "-i", keyPath,
        "-P", "\(port)",
        "-o", "StrictHostKeyChecking=no",
        "-o", "UserKnownHostsFile=/dev/null",
        "-o", "BatchMode=yes",
        "-b", batchFile.path,
        "tester@127.0.0.1"
    ])
    expect(res.exitCode == 0, "OpenSSH sftp 全流程执行成功 (exit=\(res.exitCode), stderr=\(res.stderr.trimmingCharacters(in: .whitespacesAndNewlines)))")

    let gotText = (try? String(contentsOf: gotFile, encoding: .utf8)) ?? ""
    expect(gotText == "Hello FTP & SFTP World!", "SFTP 下载文件内容完全匹配")

    let putText = (try? String(contentsOf: tempRoot.appendingPathComponent("sftp_uploaded.txt"), encoding: .utf8)) ?? ""
    expect(putText == "Uploaded via OpenSSH SFTP!", "SFTP 上传文件内容完全匹配")

    var isDir: ObjCBool = false
    let subExists = FileManager.default.fileExists(atPath: tempRoot.appendingPathComponent("sub_dir").path, isDirectory: &isDir) && isDir.boolValue
    expect(subExists, "SFTP mkdir 创建目录成功")

    let snap = tracker.sampleSnapshot()
    expect(snap.totalDownloadedBytes > 0 && snap.totalUploadedBytes > 0, "SFTP 流量统计已准确计入（下载=\(snap.totalDownloadedBytes)B, 上传=\(snap.totalUploadedBytes)B）")
}

print("\n=== 5. SFTP 免密（匿名）登录测试（无用户名、无密码、无密钥） ===")
do {
    let keyDir = FileManager.default.temporaryDirectory
        .appendingPathComponent("SFTPAnonTest-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: keyDir, withIntermediateDirectories: true, attributes: nil)
    defer { try? FileManager.default.removeItem(at: keyDir) }

    let (listenerFD, port) = try SocketHelpers.bindTCPListener(host: "127.0.0.1", port: 0)
    var cfg = ServerConfig.defaultConfig()
    cfg.rootDirectory = tempRoot.path
    cfg.permission = .readOnly
    cfg.sftpPort = port
    cfg.sftpAllowAnonymous = true

    let jail = try FileSystemJail(rootDirectory: tempRoot.path, permission: .readOnly)
    let tracker = TrafficTracker()
    let sftp = SFTPServer(listenerFD: listenerFD, config: cfg, jail: jail, tracker: tracker) { _, _, _ in }
    sftp.start()
    defer { sftp.stop() }

    let gotFile = keyDir.appendingPathComponent("anon_hello.txt")
    let batchFile = keyDir.appendingPathComponent("anon_batch.txt")
    try "ls\nget hello.txt \(gotFile.path)\nbye\n".write(to: batchFile, atomically: true, encoding: .utf8)

    // 不传 -i 密钥、不指定用户名、禁用密码与公钥，纯靠 SSH "none" 免密直连
    let res = runProcess("/usr/bin/sftp", args: [
        "-P", "\(port)",
        "-o", "StrictHostKeyChecking=no",
        "-o", "UserKnownHostsFile=/dev/null",
        "-o", "PubkeyAuthentication=no",
        "-o", "PasswordAuthentication=no",
        "-o", "KbdInteractiveAuthentication=no",
        "-o", "BatchMode=yes",
        "-b", batchFile.path,
        "127.0.0.1"
    ])
    expect(res.exitCode == 0, "OpenSSH sftp 免密直连成功 (exit=\(res.exitCode), stderr=\(res.stderr.trimmingCharacters(in: .whitespacesAndNewlines)))")
    let gotText = (try? String(contentsOf: gotFile, encoding: .utf8)) ?? ""
    expect(gotText == "Hello FTP & SFTP World!", "SFTP 免密下载文件内容完全匹配")
}

print("\n=== 6. 带宽限速器平滑节流测试 ===")
do {
    // 限速 200 KB/s，消耗 120 KB 应耗时明显大于 0.25 秒（扣除突发桶 50 KB）
    let limiter = BandwidthLimiter(bytesPerSecond: 200 * 1024)
    let t0 = ProcessInfo.processInfo.systemUptime
    for _ in 0..<6 {
        limiter.consume(bytes: 20 * 1024)
    }
    let elapsed = ProcessInfo.processInfo.systemUptime - t0
    expect(elapsed >= 0.20, String(format: "令牌桶限速生效（120KB @ 200KB/s 耗时 %.2fs）", elapsed))

    // 关闭限速后应瞬间通过
    limiter.updateLimit(bytesPerSecond: 0)
    let t1 = ProcessInfo.processInfo.systemUptime
    limiter.consume(bytes: 1024 * 1024)
    let unlimitedElapsed = ProcessInfo.processInfo.systemUptime - t1
    expect(unlimitedElapsed < 0.05, String(format: "取消限速后零延迟放行（耗时 %.4fs）", unlimitedElapsed))
}

print("\n=== 7. P0 稳定性测试：连接数上限 + 跨线程踢人无 Double-Close + 启停竞态 ===")
do {
    // 7a. FTP 最大并发连接数上限测试（maxConnections = 2）
    let (listenerFD, port) = try SocketHelpers.bindTCPListener(host: "127.0.0.1", port: 0)
    var cfg = ServerConfig.defaultConfig()
    cfg.rootDirectory = tempRoot.path
    cfg.permission = .readOnly
    cfg.ftpPort = port
    let jail = try FileSystemJail(rootDirectory: tempRoot.path, permission: .readOnly)
    let tracker = TrafficTracker()
    let ftp = FTPServer(listenerFD: listenerFD, config: cfg, jail: jail, tracker: tracker, maxConnections: 2) { _, _, _ in }
    ftp.start()
    defer {
        ftp.stop()
        tracker.disconnectAll()
    }

    let c1 = SocketHelpers.connectWithTimeout(host: "127.0.0.1", port: port, timeoutMs: 3000)
    let c2 = SocketHelpers.connectWithTimeout(host: "127.0.0.1", port: port, timeoutMs: 3000)
    defer {
        if let f = c1 { SocketHelpers.closeQuietly(f) }
        if let f = c2 { SocketHelpers.closeQuietly(f) }
    }
    var got220 = false
    if let f1 = c1, let f2 = c2 {
        SocketHelpers.configureClientSocket(f1, timeoutSeconds: 3)
        SocketHelpers.configureClientSocket(f2, timeoutSeconds: 3)
        let l1 = (try? SocketHelpers.readLineCRLF(fd: f1)) ?? ""
        let l2 = (try? SocketHelpers.readLineCRLF(fd: f2)) ?? ""
        got220 = l1.hasPrefix("220") && l2.hasPrefix("220")
    }
    expect(got220, "[P0-5] 前 2 个并发连接正常接入收到 220 欢迎语")

    // 第 3 个连接应收到 421 Too many connections
    var rejectedThird = false
    if let c3 = SocketHelpers.connectWithTimeout(host: "127.0.0.1", port: port, timeoutMs: 3000) {
        SocketHelpers.configureClientSocket(c3, timeoutSeconds: 3)
        let l3 = (try? SocketHelpers.readLineCRLF(fd: c3)) ?? ""
        rejectedThird = l3.hasPrefix("421")
        SocketHelpers.closeQuietly(c3)
    }
    expect(rejectedThird, "[P0-5] 超出 maxConnections 上限的第 3 个连接被 421 拒绝")

    // 7b. 跨线程 disconnectAll 后活跃连接迅速归零（验证 shutdownOnly 无 double-close）
    tracker.disconnectAll()
    Thread.sleep(forTimeInterval: 0.25)
    expect(tracker.activeCount() == 0, "[P0-2] 跨线程强制断开后所有会话安全退出并清理")

    // 7c. ServerCoordinator 快速启停竞态测试（验证无幽灵监听与端口泄漏）
    let coord = ServerCoordinator()
    let probeBind = try SocketHelpers.bindTCPListener(host: "127.0.0.1", port: 0)
    let testPort = probeBind.actualPort
    SocketHelpers.closeQuietly(probeBind.fd)

    var raceCfg = ServerConfig.defaultConfig()
    raceCfg.rootDirectory = tempRoot.path
    raceCfg.bindAddress = "127.0.0.1"
    raceCfg.enableFTP = true
    raceCfg.ftpPort = testPort
    raceCfg.enableSFTP = false
    raceCfg.preventSleep = false
    raceCfg.enableBonjour = false

    for _ in 0..<5 {
        coord.start(config: raceCfg)
        coord.stop()
    }
    Thread.sleep(forTimeInterval: 0.35)
    let finalStopped = (coord.currentStatus() == .stopped)
    var portFree = false
    if let rebind = try? SocketHelpers.bindTCPListener(host: "127.0.0.1", port: testPort) {
        portFree = true
        SocketHelpers.closeQuietly(rebind.fd)
    }
    expect(finalStopped && portFree, "[P0-6] 连续快速 start/stop 竞态后状态为 stopped 且端口彻底释放无幽灵服务")
}

print("\n=== 8. P1 协议边界、防滥用与 URL 编码回归测试 ===")
do {
    // 8a. P1-6: URL 特殊字符 Percent-Encoding
    let encodedQR = ConnectionURLBuilder.qrPayload(
        ip: "192.168.1.10",
        port: 2121,
        proto: .ftp,
        username: "u@name:1",
        password: "p@ss/w#rd %",
        allowAnonymous: false
    )
    let parsedURL = URL(string: encodedQR)
    let comps = URLComponents(string: encodedQR)
    expect(parsedURL != nil && parsedURL?.host == "192.168.1.10" && parsedURL?.port == 2121, "[P1-6] 含 @:/#% 空格的账密生成合法可解析 URL: \(encodedQR)")
    expect(comps?.user == "u@name:1" && comps?.password == "p@ss/w#rd %", "[P1-6] URLComponents 解码还原后的用户名与密码完全一致")

    let anonURL = ConnectionURLBuilder.sftpAddress(ip: "192.168.1.10", port: 22, username: "share", allowAnonymous: true)
    expect(anonURL == "sftp://192.168.1.10", "[P1-6] SFTP 免密模式 URL 不附带用户名与默认端口")

    // 8b. P1-2 & P0-3: FTP Bounce (PORT SSRF) 拦截 + FTP 协议层 DELE/RMD 非空目录防误删 + 连续登录失败限流
    let (listenerFD, port) = try SocketHelpers.bindTCPListener(host: "127.0.0.1", port: 0)
    var cfg = ServerConfig.defaultConfig()
    cfg.rootDirectory = tempRoot.path
    cfg.permission = .readWrite
    cfg.ftpPort = port
    cfg.username = "tester"
    cfg.password = "pass1234"
    let jail = try FileSystemJail(rootDirectory: tempRoot.path, permission: .readWrite)
    let tracker = TrafficTracker()
    let ftp = FTPServer(listenerFD: listenerFD, config: cfg, jail: jail, tracker: tracker) { _, _, _ in }
    ftp.start()
    defer {
        ftp.stop()
        tracker.disconnectAll()
    }

    let keepDir = tempRoot.appendingPathComponent("ftp_nonempty", isDirectory: true)
    try FileManager.default.createDirectory(at: keepDir, withIntermediateDirectories: true, attributes: nil)
    let keepFile = keepDir.appendingPathComponent("stay.txt")
    try "keep me".write(to: keepFile, atomically: true, encoding: .utf8)

    if let fd = SocketHelpers.connectWithTimeout(host: "127.0.0.1", port: port, timeoutMs: 3000) {
        defer { SocketHelpers.closeQuietly(fd) }
        SocketHelpers.configureClientSocket(fd, timeoutSeconds: 5)
        func sendCmd(_ cmd: String) -> String {
            if let d = (cmd + "\r\n").data(using: .utf8) {
                try? SocketHelpers.writeAll(fd: fd, data: d)
            }
            return (try? SocketHelpers.readLineCRLF(fd: fd)) ?? ""
        }

        _ = try? SocketHelpers.readLineCRLF(fd: fd) // 220
        _ = sendCmd("USER tester")
        let loginResp = sendCmd("PASS pass1234")
        expect(loginResp.hasPrefix("230"), "[P1-2] FTP 会话登录成功")

        // 异 IP PORT 攻击必须被 504 拒绝
        let bounceResp = sendCmd("PORT 192,168,99,99,40,1")
        expect(bounceResp.hasPrefix("504"), "[P1-2] 拒绝异 IP PORT 请求防 FTP Bounce SSRF (\(bounceResp))")

        // 低位特权端口 PORT 必须被 504 拒绝
        let lowPortResp = sendCmd("PORT 127,0,0,1,0,80")
        expect(lowPortResp.hasPrefix("504"), "[P1-2] 拒绝目标端口 <1024 的 PORT 请求 (\(lowPortResp))")

        // 同 IP 合法高位端口允许
        let okPortResp = sendCmd("PORT 127,0,0,1,199,200")
        expect(okPortResp.hasPrefix("200"), "[P1-2] 同 IP 合法高位 PORT 命令正常放行 (\(okPortResp))")

        // 协议层 DELE / RMD 非空目录均必须失败且保留文件
        let deleDirResp = sendCmd("DELE ftp_nonempty")
        let rmdNonEmptyResp = sendCmd("RMD ftp_nonempty")
        expect(
            deleDirResp.hasPrefix("550") && rmdNonEmptyResp.hasPrefix("550") && FileManager.default.fileExists(atPath: keepFile.path),
            "[P0-3] FTP 协议层 DELE 与 RMD 均拒绝误删非空目录且文件完好"
        )
        _ = sendCmd("QUIT")
    } else {
        expect(false, "[P1-2] 连接本地 FTP 失败")
    }

    // 8c. P1-1/P1-2: 连续 6 次错误密码触发 421 强制断开
    if let fd2 = SocketHelpers.connectWithTimeout(host: "127.0.0.1", port: port, timeoutMs: 3000) {
        defer { SocketHelpers.closeQuietly(fd2) }
        SocketHelpers.configureClientSocket(fd2, timeoutSeconds: 5)
        _ = try? SocketHelpers.readLineCRLF(fd: fd2) // 220
        var lastResp = ""
        for _ in 0..<6 {
            try? SocketHelpers.writeAll(fd: fd2, data: Data("USER tester\r\n".utf8))
            _ = try? SocketHelpers.readLineCRLF(fd: fd2)
            try? SocketHelpers.writeAll(fd: fd2, data: Data("PASS wrong_pw\r\n".utf8))
            lastResp = (try? SocketHelpers.readLineCRLF(fd: fd2)) ?? ""
        }
        expect(lastResp.hasPrefix("421"), "[P1-1] FTP 连续 6 次认证失败触发 421 强制断开 (\(lastResp))")
    } else {
        expect(false, "[P1-1] 连接本地 FTP 失败")
    }

    // 8d. P0-3 / P1-5: 真实 OpenSSH sftp 拒绝 rmdir 非空目录且内部文件完好
    let (sftpFD, sftpPort) = try SocketHelpers.bindTCPListener(host: "127.0.0.1", port: 0)
    var sftpCfg = ServerConfig.defaultConfig()
    sftpCfg.rootDirectory = tempRoot.path
    sftpCfg.permission = .readWrite
    sftpCfg.sftpPort = sftpPort
    sftpCfg.sftpAllowAnonymous = true
    let sftpSrv = SFTPServer(listenerFD: sftpFD, config: sftpCfg, jail: jail, tracker: tracker) { _, _, _ in }
    sftpSrv.start()
    defer { sftpSrv.stop() }

    let sftpBatch = tempRoot.appendingPathComponent("sftp_rmdir_test.batch")
    try "rmdir ftp_nonempty\nbye\n".write(to: sftpBatch, atomically: true, encoding: .utf8)
    let rmdirRes = runProcess("/usr/bin/sftp", args: [
        "-P", "\(sftpPort)",
        "-o", "StrictHostKeyChecking=no",
        "-o", "UserKnownHostsFile=/dev/null",
        "-o", "PubkeyAuthentication=no",
        "-o", "PasswordAuthentication=no",
        "-o", "KbdInteractiveAuthentication=no",
        "-o", "BatchMode=yes",
        "-b", sftpBatch.path,
        "127.0.0.1"
    ])
    try? FileManager.default.removeItem(at: sftpBatch)
    expect(
        rmdirRes.exitCode != 0 && FileManager.default.fileExists(atPath: keepFile.path),
        "[P0-3/P1-5] OpenSSH sftp rmdir 拒绝删除非空目录且内部文件完好"
    )
}

print("\n=== 9. P2 性能与安全细节测试：私钥 0600 原子写入 + 恒定时间比对 + DateFormatter 复用 ===")
do {
    // 9a. P2-3: 私钥 0600 原子持久化与重载一致
    let keyTestURL = tempRoot.appendingPathComponent("hostkey_dir/ssh_host_ed25519.key")
    let k1 = SSHHostKeyStore.loadOrGenerateEd25519HostKey(at: keyTestURL)
    let k2 = SSHHostKeyStore.loadOrGenerateEd25519HostKey(at: keyTestURL)
    let attrs = try FileManager.default.attributesOfItem(atPath: keyTestURL.path)
    let perm = (attrs[.posixPermissions] as? NSNumber)?.intValue ?? 0
    expect(k1.rawRepresentation == k2.rawRepresentation, "[P2-3] SSH 主机私钥持久化与二次加载一致")
    expect(perm == 0o600, String(format: "[P2-3] SSH 主机私钥原子创建权限严格为 0600 (实际 0%o)", perm))

    var warned = false
    _ = SSHHostKeyStore.loadOrGenerateEd25519HostKey(
        at: URL(fileURLWithPath: "/dev/null/cannot_create/host.key"),
        logWarning: { _ in warned = true }
    )
    expect(warned, "[P2-3] 私钥持久化失败时触发明确告警而非静默忽略")

    // 9b. P2-4: 恒定时间比较
    expect(
        ConstantTime.equals("abc123!@#", "abc123!@#")
            && !ConstantTime.equals("abc123!@#", "abc123!@$")
            && !ConstantTime.equals("short", "longer")
            && ConstantTime.equals("", ""),
        "[P2-4] 恒定时间密码比对逻辑准确"
    )

    // 9c. P2-1: 线程局部 DateFormatter 复用（1000 次格式化快速完成）
    let helloURL = tempRoot.appendingPathComponent("hello.txt")
    let t0 = ProcessInfo.processInfo.systemUptime
    var sampleLine = ""
    for _ in 0..<1000 {
        sampleLine = FileSystemJail.unixListLine(for: helloURL) ?? ""
        _ = FileSystemJail.mlsdFacts(for: helloURL)
    }
    let dt = ProcessInfo.processInfo.systemUptime - t0
    expect(sampleLine.contains("hello.txt") && dt < 0.8, String(format: "[P2-1] 线程局部 DateFormatter 缓存 1000 次列表格式化耗时 %.3fs", dt))
}

print("\n=== 10. 多语言引擎测试：系统语言解析、实时热切换与单复数 ===")
do {
    let originalPref = L10n.preference
    defer { L10n.setPreference(originalPref, persist: false) }

    expect(
        L10n.resolveEffectiveLanguage(for: .system, preferredLanguages: ["zh-Hans-CN", "en-US"]) == .zhHans,
        "[i18n] 跟随系统：zh-Hans-CN 解析为简体中文"
    )
    expect(
        L10n.resolveEffectiveLanguage(for: .system, preferredLanguages: ["en-US", "zh-Hans-CN"]) == .en,
        "[i18n] 跟随系统：en-US 解析为英文"
    )
    expect(
        L10n.resolveEffectiveLanguage(for: .system, preferredLanguages: ["ja-JP"]) == .en,
        "[i18n] 跟随系统：其他系统语言优雅回退至英文"
    )
    expect(
        L10n.resolveEffectiveLanguage(for: .zhHans, preferredLanguages: ["en-US"]) == .zhHans
            && L10n.resolveEffectiveLanguage(for: .en, preferredLanguages: ["zh-Hans-CN"]) == .en,
        "[i18n] 手动覆盖系统语言生效"
    )

    L10n.setPreference(.en, persist: false)
    expect(
        AccessPermission.readOnly.shortName == "Read-Only"
            && ServiceStatus.running.displayText == "Running"
            && (SocketError.disconnected.errorDescription == "Connection closed")
            && (JailRemovalError.notEmpty.errorDescription == "Directory is not empty")
            && L10n.plural(1, zh: "1 条", enSingular: "1 entry", enPlural: "1 entries") == "1 entry"
            && L10n.plural(3, zh: "3 条", enSingular: "3 entry", enPlural: "3 entries") == "3 entries",
        "[i18n] 切换至 English 后全部核心枚举、错误文案与单复数实时生效"
    )

    L10n.setPreference(.zhHans, persist: false)
    expect(
        AccessPermission.readOnly.shortName == "只读"
            && ServiceStatus.running.displayText == "运行中"
            && (SocketError.disconnected.errorDescription == "连接已断开")
            && (JailRemovalError.notEmpty.errorDescription == "目录非空，禁止直接删除"),
        "[i18n] 切换回简体中文后全部核心枚举与错误文案实时生效"
    )
}

print("\n=== 11. Ponytail 审计修复回归测试：数据保护 + 超长行拦截 + CTR+HMAC + 同步停服 + Shell 转义 ===")
do {
    // 11a. #7: ConstantTime.equals(Data, Data)
    let d1 = Data([0x01, 0x02, 0xFE, 0xFF])
    let d2 = Data([0x01, 0x02, 0xFE, 0xFF])
    let d3 = Data([0x01, 0x02, 0xFE, 0x00])
    let d4 = Data([0x01, 0x02])
    expect(
        ConstantTime.equals(d1, d2) && !ConstantTime.equals(d1, d3) && !ConstantTime.equals(d1, d4),
        "[Audit-#7] ConstantTime.equals(Data, Data) 恒定时间比对准确"
    )

    // 11b. #9: sftpCommand Shell 安全转义
    let simpleCmd = ConnectionURLBuilder.sftpCommand(ip: "192.168.1.5", port: 22, username: "share", allowAnonymous: false)
    let unsafeCmd = ConnectionURLBuilder.sftpCommand(ip: "192.168.1.5", port: 2222, username: "a;rm -rf / 'x'", allowAnonymous: false)
    expect(
        simpleCmd == "sftp share@192.168.1.5"
            && unsafeCmd == "sftp -P 2222 'a;rm -rf / '\\''x'\\''@192.168.1.5'",
        "[Audit-#9] sftpCommand 对含特殊字符的用户名执行 POSIX 单引号安全转义"
    )

    // 11c. #1, #5, #8, #4: FTP STOR 建连失败不清空原文件 + 超长行断开不执行尾部命令 + RNFR / 拒绝 + stop 同步释放端口
    let (listenerFD, port) = try SocketHelpers.bindTCPListener(host: "127.0.0.1", port: 0)
    var cfg = ServerConfig.defaultConfig()
    cfg.rootDirectory = tempRoot.path
    cfg.permission = .readWrite
    cfg.ftpPort = port
    cfg.username = "tester"
    cfg.password = "pass1234"
    let jail = try FileSystemJail(rootDirectory: tempRoot.path, permission: .readWrite)
    let tracker = TrafficTracker()
    let ftp = FTPServer(listenerFD: listenerFD, config: cfg, jail: jail, tracker: tracker) { _, _, _ in }
    ftp.start()

    let preciousFile = tempRoot.appendingPathComponent("precious.txt")
    try "DO NOT TRUNCATE ME".write(to: preciousFile, atomically: true, encoding: .utf8)

    if let fd = SocketHelpers.connectWithTimeout(host: "127.0.0.1", port: port, timeoutMs: 3000) {
        defer { SocketHelpers.closeQuietly(fd) }
        SocketHelpers.configureClientSocket(fd, timeoutSeconds: 5)
        func sendLine(_ cmd: String) -> String {
            try? SocketHelpers.writeAll(fd: fd, data: Data((cmd + "\r\n").utf8))
            return (try? SocketHelpers.readLineCRLF(fd: fd)) ?? ""
        }
        _ = try? SocketHelpers.readLineCRLF(fd: fd) // 220
        _ = sendLine("USER tester")
        _ = sendLine("PASS pass1234")

        // 未发 PASV/PORT 直接 STOR，先收 150 再收 425，且原文件内容完好无损
        let r150 = sendLine("STOR precious.txt")
        let r425 = (try? SocketHelpers.readLineCRLF(fd: fd)) ?? ""
        let stillIntact = ((try? String(contentsOf: preciousFile, encoding: .utf8)) ?? "") == "DO NOT TRUNCATE ME"
        expect(
            r150.hasPrefix("150") && r425.hasPrefix("425") && stillIntact,
            "[Audit-#1] FTP STOR 未建数据连接返回 425 且已有原文件内容完好未归零"
        )

        // RNFR / 必须被拒绝
        let rnfrRoot = sendLine("RNFR /")
        expect(rnfrRoot.hasPrefix("550"), "[Audit-#8] FTP RNFR / 禁止重命名共享根目录 (\(rnfrRoot))")

        // 超长命令行（> 4096 字节无换行，尾部夹带 DELE precious.txt）必须报错 500 断开且绝不执行尾部命令
        let longPayload = "NOOP " + String(repeating: "A", count: 4200) + "\r\nDELE precious.txt\r\n"
        try? SocketHelpers.writeAll(fd: fd, data: Data(longPayload.utf8))
        let overlongResp = (try? SocketHelpers.readLineCRLF(fd: fd)) ?? ""
        Thread.sleep(forTimeInterval: 0.1)
        expect(
            overlongResp.hasPrefix("500") && FileManager.default.fileExists(atPath: preciousFile.path),
            "[Audit-#5] FTP 超长命令行触发 500 断开且不将尾部当作新命令执行 (\(overlongResp))"
        )
    } else {
        expect(false, "[Audit-#1/#5/#8] 连接本地 FTP 失败")
    }

    // #4: stop() 返回后零延迟立即同端口重绑，不应出现 EADDRINUSE
    ftp.stop()
    tracker.disconnectAll()
    var immediateRebindOK = false
    if let (reboundFD, _) = try? SocketHelpers.bindTCPListener(host: "127.0.0.1", port: port) {
        immediateRebindOK = true
        SocketHelpers.closeQuietly(reboundFD)
    }
    expect(immediateRebindOK, "[Audit-#4] FTPServer.stop() 返回后无需等待即可立即重绑同一端口")

    // 11d. #10: 真实 OpenSSH sftp 强制协商 AES-256-CTR + HMAC-SHA2-256 加密传输与上传校验
    let ctrKeyDir = FileManager.default.temporaryDirectory
        .appendingPathComponent("SFTPCTRTest-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: ctrKeyDir, withIntermediateDirectories: true, attributes: nil)
    defer { try? FileManager.default.removeItem(at: ctrKeyDir) }

    let (ctrFD, ctrPort) = try SocketHelpers.bindTCPListener(host: "127.0.0.1", port: 0)
    var ctrCfg = ServerConfig.defaultConfig()
    ctrCfg.rootDirectory = tempRoot.path
    ctrCfg.permission = .readWrite
    ctrCfg.sftpPort = ctrPort
    ctrCfg.sftpAllowAnonymous = true
    let ctrTracker = TrafficTracker()
    let ctrServer = SFTPServer(listenerFD: ctrFD, config: ctrCfg, jail: jail, tracker: ctrTracker) { _, _, _ in }
    ctrServer.start()

    let ctrGot = ctrKeyDir.appendingPathComponent("ctr_got.txt")
    let ctrSrc = ctrKeyDir.appendingPathComponent("ctr_src.txt")
    let ctrPayload = String(repeating: "AES256-CTR-HMAC-SHA256-TEST-BLOCK-", count: 4000) // ~136 KB 触发多包与窗口流控
    try ctrPayload.write(to: ctrSrc, atomically: true, encoding: .utf8)
    let ctrBatch = ctrKeyDir.appendingPathComponent("ctr.batch")
    try "put \(ctrSrc.path) ctr_uploaded.txt\nget ctr_uploaded.txt \(ctrGot.path)\nbye\n".write(to: ctrBatch, atomically: true, encoding: .utf8)

    let ctrRes = runProcess("/usr/bin/sftp", args: [
        "-P", "\(ctrPort)",
        "-o", "Ciphers=aes256-ctr",
        "-o", "MACs=hmac-sha2-256",
        "-o", "StrictHostKeyChecking=no",
        "-o", "UserKnownHostsFile=/dev/null",
        "-o", "PubkeyAuthentication=no",
        "-o", "PasswordAuthentication=no",
        "-o", "KbdInteractiveAuthentication=no",
        "-o", "BatchMode=yes",
        "-b", ctrBatch.path,
        "127.0.0.1"
    ])
    let ctrGotText = (try? String(contentsOf: ctrGot, encoding: .utf8)) ?? ""
    expect(
        ctrRes.exitCode == 0 && ctrGotText == ctrPayload,
        "[Audit-#10/#7/#12] OpenSSH sftp 强制 AES-256-CTR + HMAC-SHA2-256 双向传输 136KB 完全一致 (exit=\(ctrRes.exitCode))"
    )

    ctrServer.stop()
    ctrTracker.disconnectAll()
    var sftpImmediateRebindOK = false
    if let (reboundFD, _) = try? SocketHelpers.bindTCPListener(host: "127.0.0.1", port: ctrPort) {
        sftpImmediateRebindOK = true
        SocketHelpers.closeQuietly(reboundFD)
    }
    expect(sftpImmediateRebindOK, "[Audit-#4] SFTPServer.stop() 返回后无需等待即可立即重绑同一端口")
}

print("\n=== 测试结果汇总：通过 \(passed) 项，失败 \(failed) 项 ===")
exit(failed == 0 ? 0 : 1)
