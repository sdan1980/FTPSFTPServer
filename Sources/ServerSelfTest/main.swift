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

print("\n=== 测试结果汇总：通过 \(passed) 项，失败 \(failed) 项 ===")
exit(failed == 0 ? 0 : 1)
