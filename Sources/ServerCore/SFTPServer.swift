import Foundation
import Darwin
import CryptoKit

public final class SFTPServer {
    private let listenerFD: Int32
    private let config: ServerConfig
    private let jail: FileSystemJail
    private let tracker: TrafficTracker
    private let downloadLimiter: BandwidthLimiter
    private let uploadLimiter: BandwidthLimiter
    private let maxConnections: Int
    private let hostKey: Curve25519.Signing.PrivateKey
    private let authorizedKeys: [Data]
    private let logHandler: (LogLevel, String, String) -> Void

    private let acceptQueue = DispatchQueue(label: "com.ftpsftpserver.sftp.accept")

    private let stateLock = NSLock()
    private var isStopped = false
    private var listenerClosed = false
    private var activeSessionCount = 0

    public init(
        listenerFD: Int32,
        config: ServerConfig,
        jail: FileSystemJail,
        tracker: TrafficTracker,
        downloadLimiter: BandwidthLimiter = BandwidthLimiter(bytesPerSecond: 0),
        uploadLimiter: BandwidthLimiter = BandwidthLimiter(bytesPerSecond: 0),
        maxConnections: Int = 64,
        hostKey: Curve25519.Signing.PrivateKey? = nil,
        logHandler: @escaping (LogLevel, String, String) -> Void
    ) {
        self.listenerFD = listenerFD
        self.config = config
        self.jail = jail
        self.tracker = tracker
        self.downloadLimiter = downloadLimiter
        self.uploadLimiter = uploadLimiter
        self.maxConnections = max(1, maxConnections)
        self.hostKey = hostKey ?? SSHHostKeyStore.loadOrGenerateEd25519HostKey { warn in
            logHandler(.warning, "SFTP", warn)
        }
        self.authorizedKeys = SSHHostKeyStore.parseAuthorizedEd25519Keys(config.authorizedPublicKeys)
        self.logHandler = logHandler
    }

    public func start() {
        acceptQueue.async { [weak self] in
            self?.acceptLoop()
        }
    }

    public func stop() {
        stateLock.lock()
        if isStopped {
            stateLock.unlock()
            return
        }
        isStopped = true
        stateLock.unlock()
        // 仅 shutdown 唤醒 accept，唯一 close 归 acceptLoop 的 defer
        SocketHelpers.shutdownOnly(listenerFD)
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

    private func tryAcquireSessionSlot() -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        if activeSessionCount >= maxConnections {
            return false
        }
        activeSessionCount += 1
        return true
    }

    private func releaseSessionSlot() {
        stateLock.lock()
        activeSessionCount = max(0, activeSessionCount - 1)
        stateLock.unlock()
    }

    private func acceptLoop() {
        defer { closeListenerOnce() }
        while !shouldStop() {
            var pfd = pollfd(fd: listenerFD, events: Int16(POLLIN), revents: 0)
            let pr = poll(&pfd, 1, 500)
            if pr < 0 {
                if errno == EINTR { continue }
                if shouldStop() { break }
                logHandler(.error, "SFTP", L10n.t("监听 poll 异常 (errno=\(errno))，退出监听循环", "Listener poll error (errno=\(errno)); exiting accept loop"))
                break
            }
            if pr == 0 {
                continue
            }
            if (pfd.revents & Int16(POLLNVAL | POLLERR | POLLHUP)) != 0 {
                if !shouldStop() {
                    logHandler(.warning, "SFTP", L10n.t("监听 Socket 状态异常，停止接收新连接", "Listener socket in abnormal state; stopping accept loop"))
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
                    logHandler(.warning, "SFTP", L10n.t("系统句柄或内存紧张 (errno=\(err))，暂缓接收新连接", "System descriptor or memory pressure (errno=\(err)); throttling accepts"))
                    Thread.sleep(forTimeInterval: 0.1)
                    continue
                }
                logHandler(.error, "SFTP", L10n.t("accept 发生不可恢复错误 (errno=\(err))，退出监听", "Unrecoverable accept error (errno=\(err)); exiting listener"))
                break
            }

            guard tryAcquireSessionSlot() else {
                let peer = SocketHelpers.getPeerAddress(fd: clientFD)
                logHandler(.warning, "SFTP", L10n.t("并发连接已达上限(\(maxConnections))，拒绝来自 \(peer) 的连接", "Connection limit reached (\(maxConnections)); rejected \(peer)"))
                SocketHelpers.closeQuietly(clientFD)
                continue
            }

            SocketHelpers.configureClientSocket(clientFD, timeoutSeconds: 300)
            let session = SFTPSession(
                fd: clientFD,
                config: config,
                jail: jail,
                tracker: tracker,
                downloadLimiter: downloadLimiter,
                uploadLimiter: uploadLimiter,
                hostKey: hostKey,
                authorizedKeys: authorizedKeys,
                logHandler: logHandler
            )
            Thread.detachNewThread { [weak self] in
                defer { self?.releaseSessionSlot() }
                session.run()
            }
        }
    }
}

// MARK: - SSH & SFTP 协议常量

private enum SSHMsg {
    static let disconnect: UInt8 = 1
    static let ignore: UInt8 = 2
    static let unimplemented: UInt8 = 3
    static let debug: UInt8 = 4
    static let serviceRequest: UInt8 = 5
    static let serviceAccept: UInt8 = 6
    static let extInfo: UInt8 = 7
    static let kexInit: UInt8 = 20
    static let newKeys: UInt8 = 21
    static let kexECDHInit: UInt8 = 30
    static let kexECDHReply: UInt8 = 31
    static let userauthRequest: UInt8 = 50
    static let userauthFailure: UInt8 = 51
    static let userauthSuccess: UInt8 = 52
    static let userauthPKOK: UInt8 = 60
    static let globalRequest: UInt8 = 80
    static let requestFailure: UInt8 = 82
    static let channelOpen: UInt8 = 90
    static let channelOpenConfirmation: UInt8 = 91
    static let channelOpenFailure: UInt8 = 92
    static let channelWindowAdjust: UInt8 = 93
    static let channelData: UInt8 = 94
    static let channelEOF: UInt8 = 96
    static let channelClose: UInt8 = 97
    static let channelRequest: UInt8 = 98
    static let channelSuccess: UInt8 = 99
    static let channelFailure: UInt8 = 100
}

private enum SFTPPacketType {
    static let initReq: UInt8 = 1
    static let version: UInt8 = 2
    static let open: UInt8 = 3
    static let close: UInt8 = 4
    static let read: UInt8 = 5
    static let write: UInt8 = 6
    static let lstat: UInt8 = 7
    static let fstat: UInt8 = 8
    static let setstat: UInt8 = 9
    static let fsetstat: UInt8 = 10
    static let opendir: UInt8 = 11
    static let readdir: UInt8 = 12
    static let remove: UInt8 = 13
    static let mkdir: UInt8 = 14
    static let rmdir: UInt8 = 15
    static let realpath: UInt8 = 16
    static let stat: UInt8 = 17
    static let rename: UInt8 = 18
    static let status: UInt8 = 101
    static let handle: UInt8 = 102
    static let data: UInt8 = 103
    static let name: UInt8 = 104
    static let attrs: UInt8 = 105
}

private enum SFTPStatusCode {
    static let ok: UInt32 = 0
    static let eof: UInt32 = 1
    static let noSuchFile: UInt32 = 2
    static let permissionDenied: UInt32 = 3
    static let failure: UInt32 = 4
    static let badMessage: UInt32 = 5
    static let opUnsupported: UInt32 = 8
}

private enum SFTPOpenFlags {
    static let read: UInt32 = 0x00000001
    static let write: UInt32 = 0x00000002
    static let append: UInt32 = 0x00000004
    static let creat: UInt32 = 0x00000008
    static let trunc: UInt32 = 0x00000010
    static let excl: UInt32 = 0x00000020
}

private enum SFTPAttrFlags {
    static let size: UInt32 = 0x00000001
    static let uidGid: UInt32 = 0x00000002
    static let permissions: UInt32 = 0x00000004
    static let acModTime: UInt32 = 0x00000008
}

// MARK: - 单连接 SSHv2 + SFTP v3 会话

private final class SFTPSession {
    private let fd: Int32
    private let config: ServerConfig
    private let jail: FileSystemJail
    private let tracker: TrafficTracker
    private let downloadLimiter: BandwidthLimiter
    private let uploadLimiter: BandwidthLimiter
    private let hostKey: Curve25519.Signing.PrivateKey
    private let authorizedKeys: [Data]
    private let logHandler: (LogLevel, String, String) -> Void

    private let remoteAddress: String
    private var sessionIDTracker: UUID!
    private let disconnectLock = NSLock()
    private var isForceDisconnected = false

    private let serverVersion = "SSH-2.0-FTPSFTPServer_1.2"
    private var clientVersion = ""
    private var sshSessionID: Data?

    private var rxSeq: UInt32 = 0
    private var txSeq: UInt32 = 0
    private var rxCipher: SSHCipherState?
    private var txCipher: SSHCipherState?

    private var authenticated = false
    private var authFailureCount = 0
    private let maxAuthFailures = 6
    private let maxSFTPBufferBytes = 8 * 1024 * 1024
    private let maxOpenHandles = 64

    private var channelOpen = false
    private let localChannelID: UInt32 = 0
    private var remoteChannelID: UInt32 = 0
    private var localWindowSize: UInt32 = 2 * 1024 * 1024
    private var remoteWindowSize: UInt32 = 0
    private var remoteMaxPacketSize: UInt32 = 32768
    private var sftpActive = false

    // SFTP 流缓冲与打开句柄表
    private var sftpBuffer = Data()
    private var nextHandleID: UInt64 = 1

    private enum OpenHandle {
        case file(handle: FileHandle, url: URL, virtualPath: String, writable: Bool, appendOnly: Bool)
        case directory(entries: [(name: String, url: URL)], cursor: Int)
    }
    private var openHandles: [String: OpenHandle] = [:]

    init(
        fd: Int32,
        config: ServerConfig,
        jail: FileSystemJail,
        tracker: TrafficTracker,
        downloadLimiter: BandwidthLimiter,
        uploadLimiter: BandwidthLimiter,
        hostKey: Curve25519.Signing.PrivateKey,
        authorizedKeys: [Data],
        logHandler: @escaping (LogLevel, String, String) -> Void
    ) {
        self.fd = fd
        self.config = config
        self.jail = jail
        self.tracker = tracker
        self.downloadLimiter = downloadLimiter
        self.uploadLimiter = uploadLimiter
        self.hostKey = hostKey
        self.authorizedKeys = authorizedKeys
        self.logHandler = logHandler
        self.remoteAddress = SocketHelpers.getPeerAddress(fd: fd)
    }

    func run() {
        sessionIDTracker = tracker.registerConnection(
            protocolType: .sftp,
            remoteAddress: remoteAddress
        ) { [weak self] in
            self?.forceDisconnect()
        }
        logHandler(.info, "SFTP", L10n.t("新连接来自 \(remoteAddress)", "New connection from \(remoteAddress)"))

        defer {
            closeAllHandles()
            SocketHelpers.closeQuietly(fd)
            tracker.unregisterConnection(sessionIDTracker)
            logHandler(.info, "SFTP", L10n.t("连接已断开：\(remoteAddress)", "Disconnected: \(remoteAddress)"))
        }

        do {
            try exchangeVersionBanner()
            try performKeyExchange(preReadClientKexInit: nil)
            try mainLoop()
        } catch SocketError.disconnected {
            // 客户端正常断开
        } catch {
            logHandler(.warning, "SFTP", L10n.t("\(remoteAddress) 会话结束：\(error.localizedDescription)", "\(remoteAddress) session ended: \(error.localizedDescription)"))
        }
    }

    private func forceDisconnect() {
        disconnectLock.lock()
        isForceDisconnected = true
        disconnectLock.unlock()
        // 仅 shutdown 唤醒阻塞中的读写，绝不跨线程 close(fd)
        SocketHelpers.shutdownOnly(fd)
    }

    private func isDisconnected() -> Bool {
        disconnectLock.lock()
        let v = isForceDisconnected
        disconnectLock.unlock()
        return v
    }

    private func closeAllHandles() {
        for (_, h) in openHandles {
            if case .file(let fh, _, _, _, _) = h {
                try? fh.close()
            }
        }
        openHandles.removeAll()
        tracker.updateCurrentFile(id: sessionIDTracker, file: nil)
    }

    // MARK: - SSH 传输层基础收发

    private func exchangeVersionBanner() throws {
        guard let bannerData = (serverVersion + "\r\n").data(using: .utf8) else {
            throw SSHProtocolError.invalidPacket(L10n.t("无法编码版本头", "Failed to encode SSH version banner"))
        }
        try SocketHelpers.writeAll(fd: fd, data: bannerData)

        for _ in 0..<20 {
            guard let line = try SocketHelpers.readLineCRLF(fd: fd, maxLength: 512) else {
                throw SocketError.disconnected
            }
            if line.hasPrefix("SSH-") {
                clientVersion = line
                return
            }
        }
        throw SSHProtocolError.invalidPacket(L10n.t("未收到有效 SSH 版本头", "No valid SSH version banner received"))
    }

    private func sendPacket(_ payload: Data) throws {
        let seq = txSeq
        txSeq &+= 1

        if let cipher = txCipher {
            let wire = try cipher.encryptPacket(payload: payload, seq: seq)
            try SocketHelpers.writeAll(fd: fd, data: wire)
        } else {
            // 明文封包: (4 + packet_length) 为 8 的倍数，padding >= 4
            let blockSize = 8
            var padLen = blockSize - ((5 + payload.count) % blockSize)
            if padLen < 4 { padLen += blockSize }
            let packetLen = UInt32(1 + payload.count + padLen)

            var wire = Data(capacity: 4 + Int(packetLen))
            var lenBE = packetLen.bigEndian
            withUnsafeBytes(of: &lenBE) { wire.append(contentsOf: $0) }
            wire.append(UInt8(padLen))
            wire.append(payload)
            var pad = [UInt8](repeating: 0, count: padLen)
            _ = SecRandomCopyBytes(kSecRandomDefault, padLen, &pad)
            wire.append(contentsOf: pad)
            try SocketHelpers.writeAll(fd: fd, data: wire)
        }
    }

    private func readPacket() throws -> Data {
        while true {
            let seq = rxSeq
            rxSeq &+= 1

            let payload: Data
            if let cipher = rxCipher {
                payload = try cipher.readAndDecryptPacket(fd: fd, seq: seq)
            } else {
                let lenBytes = try SocketHelpers.readExact(fd: fd, count: 4)
                let packetLen = (UInt32(lenBytes[0]) << 24)
                    | (UInt32(lenBytes[1]) << 16)
                    | (UInt32(lenBytes[2]) << 8)
                    | UInt32(lenBytes[3])
                guard packetLen >= 5, packetLen <= 256 * 1024 else {
                    throw SSHProtocolError.invalidPacket(L10n.t("明文包长度非法: \(packetLen)", "Invalid plaintext packet length: \(packetLen)"))
                }
                let body = try SocketHelpers.readExact(fd: fd, count: Int(packetLen))
                let padLen = Int(body[0])
                let payloadLen = Int(packetLen) - 1 - padLen
                guard padLen >= 4, payloadLen >= 0 else {
                    throw SSHProtocolError.invalidPacket(L10n.t("明文包 padding 非法: \(padLen)", "Invalid plaintext packet padding: \(padLen)"))
                }
                payload = body.subdata(in: 1..<(1 + payloadLen))
            }

            guard let msgType = payload.first else { continue }
            if msgType == SSHMsg.ignore || msgType == SSHMsg.debug || msgType == SSHMsg.extInfo {
                continue
            }
            if msgType == SSHMsg.disconnect {
                throw SocketError.disconnected
            }
            return payload
        }
    }

    // MARK: - Curve25519 + Ed25519 密钥交换

    private func buildServerKexInit() -> Data {
        var w = SSHWriter()
        w.writeByte(SSHMsg.kexInit)
        var cookie = [UInt8](repeating: 0, count: 16)
        _ = SecRandomCopyBytes(kSecRandomDefault, 16, &cookie)
        w.writeRaw(Data(cookie))
        w.writeNameList(["curve25519-sha256", "curve25519-sha256@libssh.org"])
        w.writeNameList(["ssh-ed25519"])
        let ciphers = [
            SSHCipherAlgorithm.aes256GCM.rawValue,
            SSHCipherAlgorithm.aes128GCM.rawValue,
            SSHCipherAlgorithm.aes256CTR.rawValue,
            SSHCipherAlgorithm.aes128CTR.rawValue
        ]
        let macs = [
            SSHMacAlgorithm.hmacSHA256.rawValue,
            SSHMacAlgorithm.hmacSHA512.rawValue
        ]
        w.writeNameList(ciphers)
        w.writeNameList(ciphers)
        w.writeNameList(macs)
        w.writeNameList(macs)
        w.writeNameList(["none"])
        w.writeNameList(["none"])
        w.writeNameList([])
        w.writeNameList([])
        w.writeBool(false)
        w.writeUInt32(0)
        return w.data
    }

    private func negotiate(client: [String], server: [String]) -> String? {
        for item in client {
            if server.contains(item) {
                return item
            }
        }
        return nil
    }

    private func performKeyExchange(preReadClientKexInit: Data?) throws {
        let serverKexInit = buildServerKexInit()
        try sendPacket(serverKexInit)

        let clientKexInit: Data
        if let pre = preReadClientKexInit {
            clientKexInit = pre
        } else {
            clientKexInit = try readPacket()
        }

        var r = SSHReader(clientKexInit)
        let msgType = try r.readByte()
        guard msgType == SSHMsg.kexInit else {
            throw SSHProtocolError.invalidPacket(L10n.t("期望 KEXINIT，收到 \(msgType)", "Expected KEXINIT, got \(msgType)"))
        }
        _ = try r.readBytes(16) // cookie
        let clientKexAlgs = try r.readNameList()
        let clientHostKeyAlgs = try r.readNameList()
        let clientEncC2S = try r.readNameList()
        let clientEncS2C = try r.readNameList()
        let clientMacC2S = try r.readNameList()
        let clientMacS2C = try r.readNameList()
        let clientCompC2S = try r.readNameList()
        let clientCompS2C = try r.readNameList()
        _ = try r.readNameList()
        _ = try r.readNameList()
        let firstKexFollows = try r.readBool()
        _ = try r.readUInt32()

        let supportedKex = ["curve25519-sha256", "curve25519-sha256@libssh.org"]
        let supportedHostKey = ["ssh-ed25519"]
        let supportedCiphers = [
            SSHCipherAlgorithm.aes256GCM.rawValue,
            SSHCipherAlgorithm.aes128GCM.rawValue,
            SSHCipherAlgorithm.aes256CTR.rawValue,
            SSHCipherAlgorithm.aes128CTR.rawValue
        ]
        let supportedMacs = [SSHMacAlgorithm.hmacSHA256.rawValue, SSHMacAlgorithm.hmacSHA512.rawValue]

        guard let chosenKex = negotiate(client: clientKexAlgs, server: supportedKex) else {
            throw SSHProtocolError.unsupportedAlgorithm("KEX: \(clientKexAlgs.joined(separator: ","))")
        }
        guard let chosenHostKey = negotiate(client: clientHostKeyAlgs, server: supportedHostKey) else {
            throw SSHProtocolError.unsupportedAlgorithm("HostKey: \(clientHostKeyAlgs.joined(separator: ","))")
        }
        guard let c2sEncStr = negotiate(client: clientEncC2S, server: supportedCiphers),
              let s2cEncStr = negotiate(client: clientEncS2C, server: supportedCiphers),
              let c2sCipher = SSHCipherAlgorithm(rawValue: c2sEncStr),
              let s2cCipher = SSHCipherAlgorithm(rawValue: s2cEncStr) else {
            throw SSHProtocolError.unsupportedAlgorithm("Cipher")
        }

        let c2sMac: SSHMacAlgorithm?
        if c2sCipher.isAEAD {
            c2sMac = nil
        } else if let m = negotiate(client: clientMacC2S, server: supportedMacs), let alg = SSHMacAlgorithm(rawValue: m) {
            c2sMac = alg
        } else {
            throw SSHProtocolError.unsupportedAlgorithm("MAC C2S")
        }

        let s2cMac: SSHMacAlgorithm?
        if s2cCipher.isAEAD {
            s2cMac = nil
        } else if let m = negotiate(client: clientMacS2C, server: supportedMacs), let alg = SSHMacAlgorithm(rawValue: m) {
            s2cMac = alg
        } else {
            throw SSHProtocolError.unsupportedAlgorithm("MAC S2C")
        }

        guard negotiate(client: clientCompC2S, server: ["none"]) != nil,
              negotiate(client: clientCompS2C, server: ["none"]) != nil else {
            throw SSHProtocolError.unsupportedAlgorithm("Compression")
        }

        // 若客户端猜错首包算法，跳过其猜测的第一个 KEX 包
        if firstKexFollows && (clientKexAlgs.first != chosenKex || clientHostKeyAlgs.first != chosenHostKey) {
            _ = try readPacket()
        }

        // 读取 SSH_MSG_KEX_ECDH_INIT (30)
        let kexInitReq = try readPacket()
        var kr = SSHReader(kexInitReq)
        guard try kr.readByte() == SSHMsg.kexECDHInit else {
            throw SSHProtocolError.invalidPacket(L10n.t("期望 KEX_ECDH_INIT", "Expected KEX_ECDH_INIT"))
        }
        let clientPubKeyBytes = try kr.readData()
        guard clientPubKeyBytes.count == 32 else {
            throw SSHProtocolError.invalidPacket(L10n.t("Curve25519 客户端公钥长度无效", "Invalid Curve25519 client public key length"))
        }

        let clientPubKey = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: clientPubKeyBytes)
        let ephemeralServerKey = Curve25519.KeyAgreement.PrivateKey()
        let serverPubKeyBytes = ephemeralServerKey.publicKey.rawRepresentation
        let sharedSecret = try ephemeralServerKey.sharedSecretFromKeyAgreement(with: clientPubKey)
        let sharedSecretRaw = sharedSecret.withUnsafeBytes { Data($0) }

        var mpintWriter = SSHWriter()
        mpintWriter.writeMPInt(unsignedBigEndian: sharedSecretRaw)
        let sharedSecretMPInt = mpintWriter.data

        let hostKeyBlob = SSHHostKeyStore.encodeEd25519PublicKeyBlob(hostKey.publicKey)

        // 计算交换哈希 H = SHA256(V_C || V_S || I_C || I_S || K_S || Q_C || Q_S || K)
        var hashInput = SSHWriter(capacity: 1024)
        hashInput.writeString(clientVersion)
        hashInput.writeString(serverVersion)
        hashInput.writeData(clientKexInit)
        hashInput.writeData(serverKexInit)
        hashInput.writeData(hostKeyBlob)
        hashInput.writeData(clientPubKeyBytes)
        hashInput.writeData(serverPubKeyBytes)
        hashInput.writeRaw(sharedSecretMPInt)

        let exchangeHash = Data(SHA256.hash(data: hashInput.data))
        if sshSessionID == nil {
            sshSessionID = exchangeHash
        }
        let sid = sshSessionID!

        let signatureRaw = try hostKey.signature(for: exchangeHash)
        var sigBlobWriter = SSHWriter()
        sigBlobWriter.writeString("ssh-ed25519")
        sigBlobWriter.writeData(signatureRaw)

        // 发送 SSH_MSG_KEX_ECDH_REPLY (31)
        var reply = SSHWriter()
        reply.writeByte(SSHMsg.kexECDHReply)
        reply.writeData(hostKeyBlob)
        reply.writeData(serverPubKeyBytes)
        reply.writeData(sigBlobWriter.data)
        try sendPacket(reply.data)

        // 发送 SSH_MSG_NEWKEYS (21)
        try sendPacket(Data([SSHMsg.newKeys]))

        // 等待客户端 SSH_MSG_NEWKEYS (21)
        let newKeysPkt = try readPacket()
        guard newKeysPkt.first == SSHMsg.newKeys else {
            throw SSHProtocolError.invalidPacket(L10n.t("期望 NEWKEYS", "Expected NEWKEYS"))
        }

        // 派生对称加密与 MAC 密钥
        let ivC2S = SSHKeyDerivation.deriveKey(sharedSecretMPInt: sharedSecretMPInt, exchangeHash: exchangeHash, letter: UInt8(ascii: "A"), sessionID: sid, length: c2sCipher.ivSize)
        let ivS2C = SSHKeyDerivation.deriveKey(sharedSecretMPInt: sharedSecretMPInt, exchangeHash: exchangeHash, letter: UInt8(ascii: "B"), sessionID: sid, length: s2cCipher.ivSize)
        let keyC2S = SSHKeyDerivation.deriveKey(sharedSecretMPInt: sharedSecretMPInt, exchangeHash: exchangeHash, letter: UInt8(ascii: "C"), sessionID: sid, length: c2sCipher.keySize)
        let keyS2C = SSHKeyDerivation.deriveKey(sharedSecretMPInt: sharedSecretMPInt, exchangeHash: exchangeHash, letter: UInt8(ascii: "D"), sessionID: sid, length: s2cCipher.keySize)
        let macKeyC2S = SSHKeyDerivation.deriveKey(sharedSecretMPInt: sharedSecretMPInt, exchangeHash: exchangeHash, letter: UInt8(ascii: "E"), sessionID: sid, length: c2sMac?.digestLength ?? 32)
        let macKeyS2C = SSHKeyDerivation.deriveKey(sharedSecretMPInt: sharedSecretMPInt, exchangeHash: exchangeHash, letter: UInt8(ascii: "F"), sessionID: sid, length: s2cMac?.digestLength ?? 32)

        rxCipher = try SSHCipherState(cipher: c2sCipher, mac: c2sMac, key: keyC2S, iv: ivC2S, macKey: macKeyC2S, isEncrypt: false)
        txCipher = try SSHCipherState(cipher: s2cCipher, mac: s2cMac, key: keyS2C, iv: ivS2C, macKey: macKeyS2C, isEncrypt: true)
    }

    // MARK: - 主消息循环（认证、通道、SFTP）

    private func mainLoop() throws {
        while true {
            let payload = try readPacket()
            if try handleSSHMessage(payload) == false {
                return
            }
        }
    }

    private func handleSSHMessage(_ payload: Data) throws -> Bool {
        var r = SSHReader(payload)
        let msgType = try r.readByte()

        switch msgType {
        case SSHMsg.kexInit:
            try performKeyExchange(preReadClientKexInit: payload)
            return true

        case SSHMsg.serviceRequest:
            let serviceName = try r.readString()
            if serviceName == "ssh-userauth" {
                var w = SSHWriter()
                w.writeByte(SSHMsg.serviceAccept)
                w.writeString("ssh-userauth")
                try sendPacket(w.data)
            } else {
                throw SSHProtocolError.invalidPacket(L10n.t("不支持的服务请求: \(serviceName)", "Unsupported service request: \(serviceName)"))
            }
            return true

        case SSHMsg.userauthRequest:
            try handleUserauth(&r)
            return true

        case SSHMsg.globalRequest:
            _ = try? r.readString()
            let wantReply = (try? r.readBool()) ?? false
            if wantReply {
                try sendPacket(Data([SSHMsg.requestFailure]))
            }
            return true

        case SSHMsg.channelOpen:
            guard authenticated else { throw SSHProtocolError.authFailed }
            let channelType = try r.readString()
            let senderChannel = try r.readUInt32()
            let initialWindow = try r.readUInt32()
            let maxPacket = try r.readUInt32()
            if channelType == "session" && !channelOpen {
                channelOpen = true
                remoteChannelID = senderChannel
                remoteWindowSize = initialWindow
                remoteMaxPacketSize = max(1024, min(maxPacket, 32768))
                localWindowSize = 2 * 1024 * 1024

                var w = SSHWriter()
                w.writeByte(SSHMsg.channelOpenConfirmation)
                w.writeUInt32(remoteChannelID)
                w.writeUInt32(localChannelID)
                w.writeUInt32(localWindowSize)
                w.writeUInt32(32768)
                try sendPacket(w.data)
            } else {
                var w = SSHWriter()
                w.writeByte(SSHMsg.channelOpenFailure)
                w.writeUInt32(senderChannel)
                w.writeUInt32(1) // ADMINISTRATIVELY_PROHIBITED
                w.writeString("Only single session channel is supported.")
                w.writeString("")
                try sendPacket(w.data)
            }
            return true

        case SSHMsg.channelRequest:
            guard authenticated && channelOpen else { return true }
            _ = try r.readUInt32() // recipient channel
            let reqType = try r.readString()
            let wantReply = try r.readBool()
            if reqType == "subsystem" {
                let subsystem = try r.readString()
                if subsystem == "sftp" {
                    sftpActive = true
                    if wantReply {
                        var w = SSHWriter()
                        w.writeByte(SSHMsg.channelSuccess)
                        w.writeUInt32(remoteChannelID)
                        try sendPacket(w.data)
                    }
                    return true
                }
            }
            if wantReply {
                var w = SSHWriter()
                w.writeByte(SSHMsg.channelFailure)
                w.writeUInt32(remoteChannelID)
                try sendPacket(w.data)
            }
            return true

        case SSHMsg.channelWindowAdjust:
            _ = try r.readUInt32()
            let bytesToAdd = try r.readUInt32()
            remoteWindowSize &+= bytesToAdd
            return true

        case SSHMsg.channelData:
            guard sftpActive else { return true }
            _ = try r.readUInt32() // recipient
            let chunk = try r.readData()
            let chunkLen = UInt32(chunk.count)
            if localWindowSize >= chunkLen {
                localWindowSize -= chunkLen
            } else {
                localWindowSize = 0
            }
            if localWindowSize < 1024 * 1024 {
                let replenish: UInt32 = 1024 * 1024
                localWindowSize &+= replenish
                var w = SSHWriter()
                w.writeByte(SSHMsg.channelWindowAdjust)
                w.writeUInt32(remoteChannelID)
                w.writeUInt32(replenish)
                try sendPacket(w.data)
            }

            guard sftpBuffer.count + chunk.count <= maxSFTPBufferBytes else {
                throw SSHProtocolError.invalidPacket(L10n.t("SFTP 接收缓冲超过上限(\(maxSFTPBufferBytes) 字节)", "SFTP receive buffer exceeded limit (\(maxSFTPBufferBytes) bytes)"))
            }
            sftpBuffer.append(chunk)
            try processSFTPBuffer()
            return true

        case SSHMsg.channelEOF:
            if channelOpen {
                // 客户端关闭了标准输入（例如 sftp 执行 bye），服务端回复 EOF + exit-status(0) + CLOSE
                var eof = SSHWriter()
                eof.writeByte(SSHMsg.channelEOF)
                eof.writeUInt32(remoteChannelID)
                try? sendPacket(eof.data)

                var exitReq = SSHWriter()
                exitReq.writeByte(SSHMsg.channelRequest)
                exitReq.writeUInt32(remoteChannelID)
                exitReq.writeString("exit-status")
                exitReq.writeBool(false)
                exitReq.writeUInt32(0)
                try? sendPacket(exitReq.data)

                var closePkt = SSHWriter()
                closePkt.writeByte(SSHMsg.channelClose)
                closePkt.writeUInt32(remoteChannelID)
                try? sendPacket(closePkt.data)

                channelOpen = false
            }
            return false

        case SSHMsg.channelClose:
            if channelOpen {
                var w = SSHWriter()
                w.writeByte(SSHMsg.channelClose)
                w.writeUInt32(remoteChannelID)
                try? sendPacket(w.data)
                channelOpen = false
            }
            return false

        default:
            var w = SSHWriter()
            w.writeByte(SSHMsg.unimplemented)
            w.writeUInt32(rxSeq &- 1)
            try sendPacket(w.data)
            return true
        }
    }

    // MARK: - 用户认证（密码 + Ed25519 公钥）

    private func handleUserauth(_ r: inout SSHReader) throws {
        let username = try r.readString()
        let serviceName = try r.readString()
        let method = try r.readString()

        // 开启 SFTP 免密（匿名）登录时，直接放行 RFC 4252 "none" 认证及客户端直接发来的密码认证
        if config.sftpAllowAnonymous {
            if method == "none" || method == "password" {
                if method == "password" {
                    _ = try? r.readBool()
                    _ = try? r.readString()
                }
                authenticated = true
                let displayUser = username.isEmpty
                    ? L10n.t("匿名 (免密)", "Anonymous (No Password)")
                    : L10n.t("\(username) (免密)", "\(username) (No Password)")
                tracker.updateUsername(id: sessionIDTracker, username: displayUser)
                logHandler(.info, "SFTP", L10n.t("\(remoteAddress) 免密登录成功（\(method)）", "\(remoteAddress) logged in without password (\(method))"))
                try sendPacket(Data([SSHMsg.userauthSuccess]))
                return
            }
        }

        let allowedMethods = authorizedKeys.isEmpty ? ["password"] : ["publickey", "password"]

        if method == "password" {
            let changeReq = try r.readBool()
            let password = try r.readString()
            if !changeReq
                && ConstantTime.equals(username, config.username)
                && ConstantTime.equals(password, config.password) {
                authenticated = true
                tracker.updateUsername(id: sessionIDTracker, username: username)
                logHandler(.info, "SFTP", L10n.t("\(remoteAddress) 用户 \(username) 密码登录成功", "\(remoteAddress) user \(username) logged in with password"))
                try sendPacket(Data([SSHMsg.userauthSuccess]))
                return
            }
            logHandler(.warning, "SFTP", L10n.t("\(remoteAddress) 用户 \(username) 密码认证失败", "\(remoteAddress) user \(username) password authentication failed"))
            try recordAuthFailureAndReply(methods: allowedMethods)
            return
        }

        if method == "publickey" && !authorizedKeys.isEmpty {
            let hasSignature = try r.readBool()
            let algName = try r.readString()
            let pubKeyBlob = try r.readData()

            guard username == config.username, algName == "ssh-ed25519" else {
                try sendUserauthFailure(methods: allowedMethods)
                return
            }

            var kr = SSHReader(pubKeyBlob)
            guard (try? kr.readString()) == "ssh-ed25519",
                  let pubRaw = try? kr.readData(),
                  pubRaw.count == 32,
                  authorizedKeys.contains(pubRaw) else {
                try sendUserauthFailure(methods: allowedMethods)
                return
            }

            if !hasSignature {
                var ok = SSHWriter()
                ok.writeByte(SSHMsg.userauthPKOK)
                ok.writeString(algName)
                ok.writeData(pubKeyBlob)
                try sendPacket(ok.data)
                return
            }

            let sigBlob = try r.readData()
            var sr = SSHReader(sigBlob)
            guard (try? sr.readString()) == "ssh-ed25519",
                  let sigRaw = try? sr.readData(),
                  let sid = sshSessionID,
                  let pubKey = try? Curve25519.Signing.PublicKey(rawRepresentation: pubRaw) else {
                try recordAuthFailureAndReply(methods: allowedMethods)
                return
            }

            var signedData = SSHWriter()
            signedData.writeData(sid)
            signedData.writeByte(SSHMsg.userauthRequest)
            signedData.writeString(username)
            signedData.writeString(serviceName)
            signedData.writeString("publickey")
            signedData.writeBool(true)
            signedData.writeString(algName)
            signedData.writeData(pubKeyBlob)

            if pubKey.isValidSignature(sigRaw, for: signedData.data) {
                authenticated = true
                tracker.updateUsername(id: sessionIDTracker, username: L10n.t("\(username) (公钥)", "\(username) (Public Key)"))
                logHandler(.info, "SFTP", L10n.t("\(remoteAddress) 用户 \(username) SSH 公钥登录成功", "\(remoteAddress) user \(username) logged in with SSH public key"))
                try sendPacket(Data([SSHMsg.userauthSuccess]))
                return
            }
            logHandler(.warning, "SFTP", L10n.t("\(remoteAddress) 用户 \(username) SSH 公钥签名验证失败", "\(remoteAddress) user \(username) SSH public key signature verification failed"))
            try recordAuthFailureAndReply(methods: allowedMethods)
            return
        }

        try sendUserauthFailure(methods: allowedMethods)
    }

    private func recordAuthFailureAndReply(methods: [String]) throws {
        authFailureCount += 1
        Thread.sleep(forTimeInterval: 0.3)
        if authFailureCount >= maxAuthFailures {
            logHandler(.warning, "SFTP", L10n.t("\(remoteAddress) 连续认证失败 \(authFailureCount) 次，强制断开连接", "\(remoteAddress) failed authentication \(authFailureCount) times in a row; disconnecting"))
            throw SSHProtocolError.authFailed
        }
        try sendUserauthFailure(methods: methods)
    }

    private func sendUserauthFailure(methods: [String]) throws {
        var w = SSHWriter()
        w.writeByte(SSHMsg.userauthFailure)
        w.writeNameList(methods)
        w.writeBool(false)
        try sendPacket(w.data)
    }

    // MARK: - 发送 SFTP 帧（自动分片 + 流控窗口等待）

    private func sendSFTPPacket(_ body: Data) throws {
        var framed = SSHWriter(capacity: 4 + body.count)
        framed.writeUInt32(UInt32(body.count))
        framed.writeRaw(body)
        let full = framed.data

        var offset = 0
        while offset < full.count {
            var waitIterations = 0
            while remoteWindowSize == 0 {
                waitIterations += 1
                if waitIterations > 1024 || isDisconnected() {
                    throw SocketError.disconnected
                }
                // 等待客户端发送 WINDOW_ADJUST，同时缓存可能并发到达的 CHANNEL_DATA（带上限防护）
                let pkt = try readPacket()
                var r = SSHReader(pkt)
                let msgType = try r.readByte()
                if msgType == SSHMsg.channelWindowAdjust {
                    _ = try r.readUInt32()
                    let add = try r.readUInt32()
                    remoteWindowSize &+= add
                } else if msgType == SSHMsg.channelData {
                    _ = try r.readUInt32()
                    let incoming = try r.readData()
                    guard sftpBuffer.count + incoming.count <= maxSFTPBufferBytes else {
                        throw SSHProtocolError.invalidPacket(L10n.t("等待窗口期间 SFTP 接收缓冲超限", "SFTP receive buffer limit exceeded while waiting for window"))
                    }
                    sftpBuffer.append(incoming)
                } else if msgType == SSHMsg.channelClose || msgType == SSHMsg.channelEOF {
                    throw SocketError.disconnected
                } else if msgType == SSHMsg.kexInit {
                    try performKeyExchange(preReadClientKexInit: pkt)
                }
            }

            let maxChunk = Int(min(remoteMaxPacketSize, remoteWindowSize))
            let chunkLen = min(full.count - offset, maxChunk)
            let slice = full.subdata(in: offset..<(offset + chunkLen))
            offset += chunkLen
            remoteWindowSize -= UInt32(chunkLen)

            var w = SSHWriter(capacity: 9 + chunkLen)
            w.writeByte(SSHMsg.channelData)
            w.writeUInt32(remoteChannelID)
            w.writeData(slice)
            try sendPacket(w.data)
        }
    }

    // MARK: - SFTP v3 子系统处理

    private func processSFTPBuffer() throws {
        while sftpBuffer.count >= 4 {
            let b0 = UInt32(sftpBuffer[sftpBuffer.startIndex])
            let b1 = UInt32(sftpBuffer[sftpBuffer.startIndex + 1])
            let b2 = UInt32(sftpBuffer[sftpBuffer.startIndex + 2])
            let b3 = UInt32(sftpBuffer[sftpBuffer.startIndex + 3])
            let pktLen = Int((b0 << 24) | (b1 << 16) | (b2 << 8) | b3)
            guard pktLen > 0, pktLen <= 4 * 1024 * 1024 else {
                throw SSHProtocolError.invalidPacket(L10n.t("SFTP 包长度异常: \(pktLen)", "Invalid SFTP packet length: \(pktLen)"))
            }
            if sftpBuffer.count < 4 + pktLen {
                return
            }
            let start = sftpBuffer.startIndex + 4
            let end = start + pktLen
            let pktBody = sftpBuffer.subdata(in: start..<end)
            sftpBuffer.removeSubrange(sftpBuffer.startIndex..<end)
            try handleSFTPPacket(pktBody)
        }
    }

    private func handleSFTPPacket(_ body: Data) throws {
        var r = SSHReader(body)
        let type = try r.readByte()

        if type == SFTPPacketType.initReq {
            _ = try r.readUInt32() // client version
            var w = SSHWriter()
            w.writeByte(SFTPPacketType.version)
            w.writeUInt32(3) // SFTP v3
            try sendSFTPPacket(w.data)
            return
        }

        let requestID = try r.readUInt32()

        switch type {
        case SFTPPacketType.realpath:
            let rawPath = try r.readString()
            let target = rawPath.isEmpty || rawPath == "." ? "/" : rawPath
            guard let resolved = jail.resolve(target, relativeTo: "/") else {
                try sendSFTPStatus(id: requestID, code: SFTPStatusCode.permissionDenied, msg: "Access denied")
                return
            }
            var w = SSHWriter()
            w.writeByte(SFTPPacketType.name)
            w.writeUInt32(requestID)
            w.writeUInt32(1)
            w.writeString(resolved.virtualPath)
            let longName = FileSystemJail.unixListLine(for: resolved.realURL, displayName: resolved.virtualPath) ?? resolved.virtualPath
            w.writeString(longName)
            writeSFTPAttrs(&w, for: resolved.realURL)
            try sendSFTPPacket(w.data)

        case SFTPPacketType.stat, SFTPPacketType.lstat:
            let path = try r.readString()
            guard let resolved = jail.resolve(path, relativeTo: "/") else {
                try sendSFTPStatus(id: requestID, code: SFTPStatusCode.permissionDenied, msg: "Access denied")
                return
            }
            guard FileManager.default.fileExists(atPath: resolved.realURL.path) else {
                try sendSFTPStatus(id: requestID, code: SFTPStatusCode.noSuchFile, msg: "No such file")
                return
            }
            var w = SSHWriter()
            w.writeByte(SFTPPacketType.attrs)
            w.writeUInt32(requestID)
            writeSFTPAttrs(&w, for: resolved.realURL)
            try sendSFTPPacket(w.data)

        case SFTPPacketType.fstat:
            let handleKey = try r.readString()
            guard case .file(_, let url, _, _, _) = openHandles[handleKey] else {
                try sendSFTPStatus(id: requestID, code: SFTPStatusCode.failure, msg: "Invalid handle")
                return
            }
            var w = SSHWriter()
            w.writeByte(SFTPPacketType.attrs)
            w.writeUInt32(requestID)
            writeSFTPAttrs(&w, for: url)
            try sendSFTPPacket(w.data)

        case SFTPPacketType.opendir:
            let path = try r.readString()
            guard let resolved = jail.resolve(path, relativeTo: "/") else {
                try sendSFTPStatus(id: requestID, code: SFTPStatusCode.permissionDenied, msg: "Access denied")
                return
            }
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: resolved.realURL.path, isDirectory: &isDir), isDir.boolValue else {
                try sendSFTPStatus(id: requestID, code: SFTPStatusCode.noSuchFile, msg: "Not a directory")
                return
            }
            let urls = (try? FileManager.default.contentsOfDirectory(
                at: resolved.realURL,
                includingPropertiesForKeys: nil,
                options: []
            )) ?? []
            let parentURL = resolved.virtualPath == "/"
                ? resolved.realURL
                : resolved.realURL.deletingLastPathComponent()
            var entries: [(name: String, url: URL)] = [
                (".", resolved.realURL),
                ("..", parentURL)
            ]
            for u in urls.sorted(by: { $0.lastPathComponent.localizedCaseInsensitiveCompare($1.lastPathComponent) == .orderedAscending }) {
                if u.lastPathComponent == ".DS_Store" { continue }
                entries.append((u.lastPathComponent, u))
            }
            guard let handleKey = allocateHandle(.directory(entries: entries, cursor: 0)) else {
                try sendSFTPStatus(id: requestID, code: SFTPStatusCode.failure, msg: "Too many open handles")
                return
            }
            var w = SSHWriter()
            w.writeByte(SFTPPacketType.handle)
            w.writeUInt32(requestID)
            w.writeString(handleKey)
            try sendSFTPPacket(w.data)

        case SFTPPacketType.readdir:
            let handleKey = try r.readString()
            guard case .directory(let entries, let cursor) = openHandles[handleKey] else {
                try sendSFTPStatus(id: requestID, code: SFTPStatusCode.failure, msg: "Invalid directory handle")
                return
            }
            if cursor >= entries.count {
                try sendSFTPStatus(id: requestID, code: SFTPStatusCode.eof, msg: "EOF")
                return
            }
            let batchEnd = min(cursor + 64, entries.count)
            let batch = entries[cursor..<batchEnd]
            openHandles[handleKey] = .directory(entries: entries, cursor: batchEnd)

            var w = SSHWriter()
            w.writeByte(SFTPPacketType.name)
            w.writeUInt32(requestID)
            w.writeUInt32(UInt32(batch.count))
            for item in batch {
                w.writeString(item.name)
                let longLine = FileSystemJail.unixListLine(for: item.url, displayName: item.name) ?? item.name
                w.writeString(longLine)
                writeSFTPAttrs(&w, for: item.url)
            }
            try sendSFTPPacket(w.data)

        case SFTPPacketType.open:
            try handleSFTPOpen(requestID: requestID, r: &r)

        case SFTPPacketType.read:
            let handleKey = try r.readString()
            let offset = try r.readUInt64()
            let reqLen = Int(min(try r.readUInt32(), 65536))
            guard case .file(let fh, let url, _, _, _) = openHandles[handleKey] else {
                try sendSFTPStatus(id: requestID, code: SFTPStatusCode.failure, msg: "Invalid file handle")
                return
            }
            do {
                try fh.seek(toOffset: offset)
                guard let chunk = try fh.read(upToCount: reqLen), !chunk.isEmpty else {
                    try sendSFTPStatus(id: requestID, code: SFTPStatusCode.eof, msg: "EOF")
                    return
                }
                downloadLimiter.consume(bytes: chunk.count) { [weak self] in
                    self?.isDisconnected() ?? true
                }
                if isDisconnected() {
                    throw SocketError.disconnected
                }
                tracker.updateCurrentFile(id: sessionIDTracker, file: "↓ \(url.lastPathComponent)")
                tracker.recordBytesSent(id: sessionIDTracker, count: UInt64(chunk.count))

                var w = SSHWriter(capacity: 9 + chunk.count)
                w.writeByte(SFTPPacketType.data)
                w.writeUInt32(requestID)
                w.writeData(chunk)
                try sendSFTPPacket(w.data)
            } catch let sockErr as SocketError {
                throw sockErr
            } catch {
                try sendSFTPStatus(id: requestID, code: SFTPStatusCode.failure, msg: "Read error")
            }

        case SFTPPacketType.write:
            let handleKey = try r.readString()
            let offset = try r.readUInt64()
            let payload = try r.readData()
            guard case .file(let fh, let url, _, let writable, let appendOnly) = openHandles[handleKey] else {
                try sendSFTPStatus(id: requestID, code: SFTPStatusCode.failure, msg: "Invalid file handle")
                return
            }
            guard writable else {
                try sendSFTPStatus(id: requestID, code: SFTPStatusCode.permissionDenied, msg: "Read-only handle")
                return
            }
            do {
                uploadLimiter.consume(bytes: payload.count) { [weak self] in
                    self?.isDisconnected() ?? true
                }
                if isDisconnected() {
                    throw SocketError.disconnected
                }
                if appendOnly {
                    _ = try fh.seekToEnd()
                } else {
                    try fh.seek(toOffset: offset)
                }
                try fh.write(contentsOf: payload)
                tracker.updateCurrentFile(id: sessionIDTracker, file: "↑ \(url.lastPathComponent)")
                tracker.recordBytesReceived(id: sessionIDTracker, count: UInt64(payload.count))
                try sendSFTPStatus(id: requestID, code: SFTPStatusCode.ok, msg: "OK")
            } catch let sockErr as SocketError {
                throw sockErr
            } catch {
                try sendSFTPStatus(id: requestID, code: SFTPStatusCode.failure, msg: "Write error")
            }

        case SFTPPacketType.close:
            let handleKey = try r.readString()
            if let removed = openHandles.removeValue(forKey: handleKey) {
                if case .file(let fh, _, let vpath, let writable, _) = removed {
                    try? fh.close()
                    logHandler(.info, "SFTP", L10n.t("\(remoteAddress) 关闭文件 \(vpath) (\(writable ? "写入" : "读取"))", "\(remoteAddress) closed file \(vpath) (\(writable ? "write" : "read"))"))
                }
                if openHandles.isEmpty {
                    tracker.updateCurrentFile(id: sessionIDTracker, file: nil)
                }
            }
            try sendSFTPStatus(id: requestID, code: SFTPStatusCode.ok, msg: "OK")

        case SFTPPacketType.mkdir:
            let path = try r.readString()
            guard jail.canCreateDirectory else {
                try sendSFTPStatus(id: requestID, code: SFTPStatusCode.permissionDenied, msg: "Permission denied")
                return
            }
            guard let resolved = jail.resolve(path, relativeTo: "/") else {
                try sendSFTPStatus(id: requestID, code: SFTPStatusCode.permissionDenied, msg: "Access denied")
                return
            }
            do {
                try FileManager.default.createDirectory(at: resolved.realURL, withIntermediateDirectories: false, attributes: nil)
                logHandler(.info, "SFTP", L10n.t("\(remoteAddress) 新建目录 \(resolved.virtualPath)", "\(remoteAddress) created directory \(resolved.virtualPath)"))
                try sendSFTPStatus(id: requestID, code: SFTPStatusCode.ok, msg: "OK")
            } catch {
                try sendSFTPStatus(id: requestID, code: SFTPStatusCode.failure, msg: "Create directory failed")
            }

        case SFTPPacketType.remove:
            let path = try r.readString()
            guard jail.canDeleteOrRename else {
                try sendSFTPStatus(id: requestID, code: SFTPStatusCode.permissionDenied, msg: "Permission denied")
                return
            }
            guard let resolved = jail.resolve(path, relativeTo: "/"), resolved.virtualPath != "/" else {
                try sendSFTPStatus(id: requestID, code: SFTPStatusCode.permissionDenied, msg: "Access denied")
                return
            }
            do {
                try jail.removeFileOnly(at: resolved.realURL)
                logHandler(.info, "SFTP", L10n.t("\(remoteAddress) 删除文件 \(resolved.virtualPath)", "\(remoteAddress) deleted file \(resolved.virtualPath)"))
                try sendSFTPStatus(id: requestID, code: SFTPStatusCode.ok, msg: "OK")
            } catch JailRemovalError.notFound {
                try sendSFTPStatus(id: requestID, code: SFTPStatusCode.noSuchFile, msg: "No such file")
            } catch {
                try sendSFTPStatus(id: requestID, code: SFTPStatusCode.failure, msg: "Delete failed")
            }

        case SFTPPacketType.rmdir:
            let path = try r.readString()
            guard jail.canDeleteOrRename else {
                try sendSFTPStatus(id: requestID, code: SFTPStatusCode.permissionDenied, msg: "Permission denied")
                return
            }
            guard let resolved = jail.resolve(path, relativeTo: "/"), resolved.virtualPath != "/" else {
                try sendSFTPStatus(id: requestID, code: SFTPStatusCode.permissionDenied, msg: "Access denied")
                return
            }
            do {
                try jail.removeEmptyDirectoryOnly(at: resolved.realURL)
                logHandler(.info, "SFTP", L10n.t("\(remoteAddress) 删除空目录 \(resolved.virtualPath)", "\(remoteAddress) removed directory \(resolved.virtualPath)"))
                try sendSFTPStatus(id: requestID, code: SFTPStatusCode.ok, msg: "OK")
            } catch JailRemovalError.notFound {
                try sendSFTPStatus(id: requestID, code: SFTPStatusCode.noSuchFile, msg: "No such directory")
            } catch {
                try sendSFTPStatus(id: requestID, code: SFTPStatusCode.failure, msg: "Remove directory failed")
            }

        case SFTPPacketType.rename:
            let oldPath = try r.readString()
            let newPath = try r.readString()
            guard jail.canDeleteOrRename else {
                try sendSFTPStatus(id: requestID, code: SFTPStatusCode.permissionDenied, msg: "Permission denied")
                return
            }
            guard let from = jail.resolve(oldPath, relativeTo: "/"),
                  let to = jail.resolve(newPath, relativeTo: "/"),
                  from.virtualPath != "/" else {
                try sendSFTPStatus(id: requestID, code: SFTPStatusCode.permissionDenied, msg: "Access denied")
                return
            }
            do {
                try FileManager.default.moveItem(at: from.realURL, to: to.realURL)
                logHandler(.info, "SFTP", L10n.t("\(remoteAddress) 重命名 \(from.virtualPath) -> \(to.virtualPath)", "\(remoteAddress) renamed \(from.virtualPath) -> \(to.virtualPath)"))
                try sendSFTPStatus(id: requestID, code: SFTPStatusCode.ok, msg: "OK")
            } catch {
                try sendSFTPStatus(id: requestID, code: SFTPStatusCode.failure, msg: "Rename failed")
            }

        case SFTPPacketType.setstat, SFTPPacketType.fsetstat:
            // 上传完成后客户端经常调用 setstat 同步时间戳/权限，兼容返回 OK（只读时拒绝）
            if jail.permission == .readOnly {
                try sendSFTPStatus(id: requestID, code: SFTPStatusCode.permissionDenied, msg: "Read-only mode")
            } else {
                try sendSFTPStatus(id: requestID, code: SFTPStatusCode.ok, msg: "OK")
            }

        default:
            try sendSFTPStatus(id: requestID, code: SFTPStatusCode.opUnsupported, msg: "Unsupported operation")
        }
    }

    private func handleSFTPOpen(requestID: UInt32, r: inout SSHReader) throws {
        let path = try r.readString()
        let pflags = try r.readUInt32()
        // 忽略后续可选 attrs 字段

        guard let resolved = jail.resolve(path, relativeTo: "/") else {
            try sendSFTPStatus(id: requestID, code: SFTPStatusCode.permissionDenied, msg: "Access denied")
            return
        }

        let wantsWrite = (pflags & (SFTPOpenFlags.write | SFTPOpenFlags.append | SFTPOpenFlags.creat | SFTPOpenFlags.trunc)) != 0
        let exists = FileManager.default.fileExists(atPath: resolved.realURL.path)

        if wantsWrite {
            guard jail.canWrite(targetExists: exists) else {
                logHandler(.warning, "SFTP", L10n.t("\(remoteAddress) 拒绝写入 \(resolved.virtualPath)（当前权限：\(jail.permission.shortName)）", "\(remoteAddress) write denied for \(resolved.virtualPath) (permission: \(jail.permission.shortName))"))
                try sendSFTPStatus(id: requestID, code: SFTPStatusCode.permissionDenied, msg: "Permission denied")
                return
            }
            if exists && (pflags & SFTPOpenFlags.excl) != 0 && (pflags & SFTPOpenFlags.creat) != 0 {
                try sendSFTPStatus(id: requestID, code: SFTPStatusCode.failure, msg: "File already exists")
                return
            }
            if !exists {
                if (pflags & SFTPOpenFlags.creat) == 0 {
                    try sendSFTPStatus(id: requestID, code: SFTPStatusCode.noSuchFile, msg: "No such file")
                    return
                }
                guard FileManager.default.createFile(atPath: resolved.realURL.path, contents: nil, attributes: nil) else {
                    try sendSFTPStatus(id: requestID, code: SFTPStatusCode.failure, msg: "Cannot create file")
                    return
                }
            }
            guard let fh = try? FileHandle(forUpdating: resolved.realURL) else {
                try sendSFTPStatus(id: requestID, code: SFTPStatusCode.failure, msg: "Cannot open file for writing")
                return
            }
            let appendOnly = (pflags & SFTPOpenFlags.append) != 0
            if (pflags & SFTPOpenFlags.trunc) != 0 {
                try? fh.truncate(atOffset: 0)
            }
            guard let key = allocateHandle(.file(handle: fh, url: resolved.realURL, virtualPath: resolved.virtualPath, writable: true, appendOnly: appendOnly)) else {
                try? fh.close()
                try sendSFTPStatus(id: requestID, code: SFTPStatusCode.failure, msg: "Too many open handles")
                return
            }
            logHandler(.info, "SFTP", L10n.t("\(remoteAddress) 打开写入 \(resolved.virtualPath)", "\(remoteAddress) opened for writing \(resolved.virtualPath)"))
            var w = SSHWriter()
            w.writeByte(SFTPPacketType.handle)
            w.writeUInt32(requestID)
            w.writeString(key)
            try sendSFTPPacket(w.data)
        } else {
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: resolved.realURL.path, isDirectory: &isDir), !isDir.boolValue else {
                try sendSFTPStatus(id: requestID, code: SFTPStatusCode.noSuchFile, msg: "No such file")
                return
            }
            guard let fh = try? FileHandle(forReadingFrom: resolved.realURL) else {
                try sendSFTPStatus(id: requestID, code: SFTPStatusCode.permissionDenied, msg: "Cannot open file")
                return
            }
            guard let key = allocateHandle(.file(handle: fh, url: resolved.realURL, virtualPath: resolved.virtualPath, writable: false, appendOnly: false)) else {
                try? fh.close()
                try sendSFTPStatus(id: requestID, code: SFTPStatusCode.failure, msg: "Too many open handles")
                return
            }
            logHandler(.info, "SFTP", L10n.t("\(remoteAddress) 打开读取 \(resolved.virtualPath)", "\(remoteAddress) opened for reading \(resolved.virtualPath)"))
            var w = SSHWriter()
            w.writeByte(SFTPPacketType.handle)
            w.writeUInt32(requestID)
            w.writeString(key)
            try sendSFTPPacket(w.data)
        }
    }

    private func allocateHandle(_ handle: OpenHandle) -> String? {
        guard openHandles.count < maxOpenHandles else {
            return nil
        }
        let key = "h\(nextHandleID)"
        nextHandleID += 1
        openHandles[key] = handle
        return key
    }

    private func sendSFTPStatus(id: UInt32, code: UInt32, msg: String) throws {
        var w = SSHWriter()
        w.writeByte(SFTPPacketType.status)
        w.writeUInt32(id)
        w.writeUInt32(code)
        w.writeString(msg)
        w.writeString("")
        try sendSFTPPacket(w.data)
    }

    private func writeSFTPAttrs(_ w: inout SSHWriter, for url: URL) {
        let attrs = (try? FileManager.default.attributesOfItem(atPath: url.path)) ?? [:]
        let fileType = (attrs[.type] as? FileAttributeType) ?? .typeRegular
        let isDir = fileType == .typeDirectory
        let size = (attrs[.size] as? NSNumber)?.uint64Value ?? 0
        let uid = (attrs[.ownerAccountID] as? NSNumber)?.uint32Value ?? getuid()
        let gid = (attrs[.groupOwnerAccountID] as? NSNumber)?.uint32Value ?? getgid()
        let rawPerm = (attrs[.posixPermissions] as? NSNumber)?.uint32Value ?? (isDir ? 0o755 : 0o644)
        let typeBits: UInt32 = isDir ? 0o040000 : 0o100000
        let mode = typeBits | (rawPerm & 0o7777)
        let mtime = UInt32(max(0, Int(((attrs[.modificationDate] as? Date) ?? Date()).timeIntervalSince1970)))

        let flags = SFTPAttrFlags.size | SFTPAttrFlags.uidGid | SFTPAttrFlags.permissions | SFTPAttrFlags.acModTime
        w.writeUInt32(flags)
        w.writeUInt64(size)
        w.writeUInt32(uid)
        w.writeUInt32(gid)
        w.writeUInt32(mode)
        w.writeUInt32(mtime)
        w.writeUInt32(mtime)
    }
}
