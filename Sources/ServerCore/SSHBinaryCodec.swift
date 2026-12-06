import Foundation
import Darwin
import CryptoKit
import CommonCrypto

/// 恒定时间字节/字符串比较，避免密码校验的时序侧信道差异
public enum ConstantTime {
    public static func equals(_ lhs: Data, _ rhs: Data) -> Bool {
        let a = Array(lhs)
        let b = Array(rhs)
        let maxLen = max(a.count, b.count)
        var diff: UInt8 = (a.count == b.count) ? 0 : 1
        for i in 0..<maxLen {
            let ca: UInt8 = i < a.count ? a[i] : 0
            let cb: UInt8 = i < b.count ? b[i] : 0
            diff |= (ca ^ cb)
        }
        return diff == 0
    }

    public static func equals(_ lhs: String, _ rhs: String) -> Bool {
        equals(Data(lhs.utf8), Data(rhs.utf8))
    }
}

// MARK: - SSH 二进制读写缓冲

public struct SSHWriter {
    public private(set) var data = Data()

    public init(capacity: Int = 256) {
        data.reserveCapacity(capacity)
    }

    public mutating func writeByte(_ value: UInt8) {
        data.append(value)
    }

    public mutating func writeBool(_ value: Bool) {
        data.append(value ? 1 : 0)
    }

    public mutating func writeUInt32(_ value: UInt32) {
        var be = value.bigEndian
        withUnsafeBytes(of: &be) { data.append(contentsOf: $0) }
    }

    public mutating func writeUInt64(_ value: UInt64) {
        var be = value.bigEndian
        withUnsafeBytes(of: &be) { data.append(contentsOf: $0) }
    }

    public mutating func writeData(_ bytes: Data) {
        writeUInt32(UInt32(bytes.count))
        data.append(bytes)
    }

    public mutating func writeString(_ str: String) {
        let bytes = Data(str.utf8)
        writeData(bytes)
    }

    public mutating func writeNameList(_ items: [String]) {
        writeString(items.joined(separator: ","))
    }

    /// RFC 4251 / RFC 8731 无符号大端整数 mpint 编码
    public mutating func writeMPInt(unsignedBigEndian raw: Data) {
        var bytes = Array(raw)
        while let first = bytes.first, first == 0 {
            bytes.removeFirst()
        }
        if bytes.isEmpty {
            writeUInt32(0)
            return
        }
        if (bytes[0] & 0x80) != 0 {
            bytes.insert(0, at: 0)
        }
        writeUInt32(UInt32(bytes.count))
        data.append(contentsOf: bytes)
    }

    public mutating func writeRaw(_ bytes: Data) {
        data.append(bytes)
    }
}

public struct SSHReader {
    private let bytes: [UInt8]
    public private(set) var offset: Int = 0

    public init(_ data: Data) {
        self.bytes = Array(data)
    }

    public mutating func readByte() throws -> UInt8 {
        guard offset < bytes.count else { throw SSHProtocolError.truncatedPacket }
        let v = bytes[offset]
        offset += 1
        return v
    }

    public mutating func readBool() throws -> Bool {
        return try readByte() != 0
    }

    public mutating func readUInt32() throws -> UInt32 {
        guard offset + 4 <= bytes.count else { throw SSHProtocolError.truncatedPacket }
        let v = (UInt32(bytes[offset]) << 24)
            | (UInt32(bytes[offset + 1]) << 16)
            | (UInt32(bytes[offset + 2]) << 8)
            | UInt32(bytes[offset + 3])
        offset += 4
        return v
    }

    public mutating func readUInt64() throws -> UInt64 {
        let hi = UInt64(try readUInt32())
        let lo = UInt64(try readUInt32())
        return (hi << 32) | lo
    }

    public mutating func readBytes(_ count: Int) throws -> Data {
        guard count >= 0, offset + count <= bytes.count else {
            throw SSHProtocolError.truncatedPacket
        }
        let sub = Data(bytes[offset..<(offset + count)])
        offset += count
        return sub
    }

    public mutating func readData() throws -> Data {
        let len = Int(try readUInt32())
        guard len >= 0, len <= 16 * 1024 * 1024 else {
            throw SSHProtocolError.invalidPacket(L10n.t("数据长度异常: \(len)", "Invalid data length: \(len)"))
        }
        return try readBytes(len)
    }

    public mutating func readString() throws -> String {
        let d = try readData()
        return String(data: d, encoding: .utf8) ?? String(data: d, encoding: .isoLatin1) ?? ""
    }

    public mutating func readNameList() throws -> [String] {
        let s = try readString()
        if s.isEmpty { return [] }
        return s.split(separator: ",").map { String($0) }
    }
}

public enum SSHProtocolError: LocalizedError {
    case truncatedPacket
    case invalidPacket(String)
    case unsupportedAlgorithm(String)
    case cryptoError(String)
    case authFailed

    public var errorDescription: String? {
        switch self {
        case .truncatedPacket: return L10n.t("SSH 数据包不完整", "Incomplete SSH packet")
        case .invalidPacket(let msg): return L10n.t("无效的 SSH 数据包：\(msg)", "Invalid SSH packet: \(msg)")
        case .unsupportedAlgorithm(let msg): return L10n.t("无法协商兼容的 SSH 算法：\(msg)", "Unable to negotiate compatible SSH algorithm: \(msg)")
        case .cryptoError(let msg): return L10n.t("SSH 加解密错误：\(msg)", "SSH crypto error: \(msg)")
        case .authFailed: return L10n.t("SSH 认证失败", "SSH authentication failed")
        }
    }
}

// MARK: - 持久化 Ed25519 主机密钥 & 公钥解析

public enum SSHHostKeyStore {
    public static func defaultHostKeyURL() -> URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        let dir = appSupport.appendingPathComponent("FTPSFTPServer", isDirectory: true)
        return dir.appendingPathComponent("ssh_host_ed25519.key")
    }

    public static func loadOrGenerateEd25519HostKey(
        at customURL: URL? = nil,
        logWarning: ((String) -> Void)? = nil
    ) -> Curve25519.Signing.PrivateKey {
        let keyURL = customURL ?? defaultHostKeyURL()
        let dir = keyURL.deletingLastPathComponent()

        if let raw = try? Data(contentsOf: keyURL),
           raw.count == 32,
           let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: raw) {
            return key
        }

        let newKey = Curve25519.Signing.PrivateKey()
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: nil)
            try writePrivateKeySecurely(newKey.rawRepresentation, to: keyURL)
        } catch {
            logWarning?(
                L10n.t(
                    "无法持久化保存 SSH 主机密钥（\(keyURL.path)）：\(error.localizedDescription)。下次重启将重新生成主机指纹。",
                    "Unable to persist SSH host key (\(keyURL.path)): \(error.localizedDescription). A new host fingerprint will be generated on next launch."
                )
            )
        }
        return newKey
    }

    /// 使用 POSIX open(..., 0o600) 原子以 0600 权限创建并写入私钥，消除先 0644 后 chmod 的权限竞态窗口
    private static func writePrivateKeySecurely(_ raw: Data, to url: URL) throws {
        let tmpPath = url.path + ".tmp.\(UUID().uuidString.prefix(8))"
        let fd = Darwin.open(tmpPath, O_WRONLY | O_CREAT | O_TRUNC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno), userInfo: [
                NSLocalizedDescriptionKey: String(cString: strerror(errno))
            ])
        }
        var writeFailed: Int32 = 0
        raw.withUnsafeBytes { ptr in
            guard let base = ptr.baseAddress else { return }
            var total = 0
            while total < raw.count {
                let n = Darwin.write(fd, base.advanced(by: total), raw.count - total)
                if n < 0 {
                    if errno == EINTR { continue }
                    writeFailed = errno
                    break
                }
                total += n
            }
        }
        let closeRes = Darwin.close(fd)
        if writeFailed != 0 || closeRes != 0 {
            Darwin.unlink(tmpPath)
            let err = writeFailed != 0 ? writeFailed : errno
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(err), userInfo: [
                NSLocalizedDescriptionKey: String(cString: strerror(err))
            ])
        }
        if Darwin.rename(tmpPath, url.path) != 0 {
            let err = errno
            Darwin.unlink(tmpPath)
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(err), userInfo: [
                NSLocalizedDescriptionKey: String(cString: strerror(err))
            ])
        }
    }

    /// 解析 OpenSSH 格式的 authorized_keys 文本，提取所有 ssh-ed25519 原始 32 字节公钥
    public static func parseAuthorizedEd25519Keys(_ text: String) -> [Data] {
        var result: [Data] = []
        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty || line.hasPrefix("#") { continue }
            let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard parts.count >= 2, parts[0] == "ssh-ed25519",
                  let blob = Data(base64Encoded: String(parts[1])) else {
                continue
            }
            var reader = SSHReader(blob)
            if let keyType = try? reader.readString(),
               keyType == "ssh-ed25519",
               let pubRaw = try? reader.readData(),
               pubRaw.count == 32 {
                result.append(pubRaw)
            }
        }
        return result
    }

    public static func encodeEd25519PublicKeyBlob(_ publicKey: Curve25519.Signing.PublicKey) -> Data {
        var w = SSHWriter()
        w.writeString("ssh-ed25519")
        w.writeData(publicKey.rawRepresentation)
        return w.data
    }
}

// MARK: - SSHv2 传输层加解密（CryptoKit AES-GCM + CommonCrypto AES-CTR + HMAC-SHA2）

public enum SSHCipherAlgorithm: String {
    case aes256GCM = "aes256-gcm@openssh.com"
    case aes128GCM = "aes128-gcm@openssh.com"
    case aes256CTR = "aes256-ctr"
    case aes128CTR = "aes128-ctr"

    public var isAEAD: Bool {
        self == .aes256GCM || self == .aes128GCM
    }

    public var keySize: Int {
        (self == .aes256GCM || self == .aes256CTR) ? 32 : 16
    }

    public var ivSize: Int {
        isAEAD ? 12 : 16
    }
}

public enum SSHMacAlgorithm: String {
    case hmacSHA256 = "hmac-sha2-256"
    case hmacSHA512 = "hmac-sha2-512"

    public var digestLength: Int {
        self == .hmacSHA256 ? 32 : 64
    }
}

public final class SSHCipherState {
    private let cipher: SSHCipherAlgorithm
    private let mac: SSHMacAlgorithm?
    private let key: Data
    private var iv: [UInt8]
    private let macKey: Data
    private var ctrCryptor: CCCryptorRef?

    public init(
        cipher: SSHCipherAlgorithm,
        mac: SSHMacAlgorithm?,
        key: Data,
        iv: Data,
        macKey: Data,
        isEncrypt: Bool
    ) throws {
        self.cipher = cipher
        self.mac = mac
        self.key = key
        self.iv = Array(iv)
        self.macKey = macKey

        if !cipher.isAEAD {
            var ref: CCCryptorRef?
            let op: CCOperation = isEncrypt ? CCOperation(kCCEncrypt) : CCOperation(kCCDecrypt)
            let status = key.withUnsafeBytes { keyPtr in
                iv.withUnsafeBytes { ivPtr in
                    CCCryptorCreateWithMode(
                        op,
                        CCMode(kCCModeCTR),
                        CCAlgorithm(kCCAlgorithmAES),
                        CCPadding(ccNoPadding),
                        ivPtr.baseAddress,
                        keyPtr.baseAddress,
                        key.count,
                        nil,
                        0,
                        0,
                        CCModeOptions(kCCModeOptionCTR_BE),
                        &ref
                    )
                }
            }
            guard status == kCCSuccess, let created = ref else {
                throw SSHProtocolError.cryptoError(L10n.t("初始化 AES-CTR 失败: \(status)", "Failed to initialize AES-CTR: \(status)"))
            }
            self.ctrCryptor = created
        }
    }

    deinit {
        if let ref = ctrCryptor {
            CCCryptorRelease(ref)
        }
    }

    private func incrementGCMNonce() {
        // RFC 5647: 12 字节 IV = 4 字节固定前缀 + 8 字节大端无符号计数器
        var idx = 11
        while idx >= 4 {
            let (next, overflow) = iv[idx].addingReportingOverflow(1)
            iv[idx] = next
            if !overflow { break }
            idx -= 1
        }
    }

    private func ctrUpdate(_ input: Data) throws -> Data {
        guard let ref = ctrCryptor else {
            throw SSHProtocolError.cryptoError(L10n.t("AES-CTR 未初始化", "AES-CTR not initialized"))
        }
        var output = Data(count: input.count)
        var moved: Int = 0
        let status = input.withUnsafeBytes { inPtr in
            output.withUnsafeMutableBytes { outPtr in
                CCCryptorUpdate(ref, inPtr.baseAddress, input.count, outPtr.baseAddress, input.count, &moved)
            }
        }
        guard status == kCCSuccess, moved == input.count else {
            throw SSHProtocolError.cryptoError(L10n.t("AES-CTR 处理失败: \(status)", "AES-CTR processing failed: \(status)"))
        }
        return output
    }

    private func computeMAC(seq: UInt32, unencryptedPacket: Data) -> Data {
        var macInput = Data(capacity: 4 + unencryptedPacket.count)
        var seqBE = seq.bigEndian
        withUnsafeBytes(of: &seqBE) { macInput.append(contentsOf: $0) }
        macInput.append(unencryptedPacket)

        let symKey = SymmetricKey(data: macKey)
        if mac == .hmacSHA512 {
            let code = HMAC<SHA512>.authenticationCode(for: macInput, using: symKey)
            return Data(code)
        } else {
            let code = HMAC<SHA256>.authenticationCode(for: macInput, using: symKey)
            return Data(code)
        }
    }

    /// 加密并封包完整 SSHv2 二进制数据帧
    public func encryptPacket(payload: Data, seq: UInt32) throws -> Data {
        if cipher.isAEAD {
            // OpenSSH AES-GCM: packet_length 本身必须为 16 的倍数，且明文作为 AAD 附在密文前
            let blockSize = 16
            var padLen = blockSize - ((1 + payload.count) % blockSize)
            if padLen < 4 { padLen += blockSize }

            let packetLength = UInt32(1 + payload.count + padLen)
            var lengthBytes = Data(count: 4)
            var lenBE = packetLength.bigEndian
            withUnsafeBytes(of: &lenBE) { lengthBytes.replaceSubrange(0..<4, with: $0) }

            var plaintext = Data(capacity: Int(packetLength))
            plaintext.append(UInt8(padLen))
            plaintext.append(payload)
            var pad = [UInt8](repeating: 0, count: padLen)
            _ = SecRandomCopyBytes(kSecRandomDefault, padLen, &pad)
            plaintext.append(contentsOf: pad)

            let nonce = try AES.GCM.Nonce(data: Data(iv))
            incrementGCMNonce()
            let sealed = try AES.GCM.seal(
                plaintext,
                using: SymmetricKey(data: key),
                nonce: nonce,
                authenticating: lengthBytes
            )

            var wire = Data(capacity: 4 + sealed.ciphertext.count + sealed.tag.count)
            wire.append(lengthBytes)
            wire.append(sealed.ciphertext)
            wire.append(sealed.tag)
            return wire
        } else {
            // AES-CTR + HMAC-SHA2: (4 + packet_length) 为 16 的倍数
            let blockSize = 16
            var padLen = blockSize - ((5 + payload.count) % blockSize)
            if padLen < 4 { padLen += blockSize }

            let packetLength = UInt32(1 + payload.count + padLen)
            var unencrypted = Data(capacity: 4 + Int(packetLength))
            var lenBE = packetLength.bigEndian
            withUnsafeBytes(of: &lenBE) { unencrypted.append(contentsOf: $0) }
            unencrypted.append(UInt8(padLen))
            unencrypted.append(payload)
            var pad = [UInt8](repeating: 0, count: padLen)
            _ = SecRandomCopyBytes(kSecRandomDefault, padLen, &pad)
            unencrypted.append(contentsOf: pad)

            let macTag = computeMAC(seq: seq, unencryptedPacket: unencrypted)
            let encrypted = try ctrUpdate(unencrypted)
            var wire = Data(capacity: encrypted.count + macTag.count)
            wire.append(encrypted)
            wire.append(macTag)
            return wire
        }
    }

    /// 从 Socket 读取并解密一条完整的 SSHv2 Payload
    public func readAndDecryptPacket(fd: Int32, seq: UInt32) throws -> Data {
        if cipher.isAEAD {
            let lengthBytes = try SocketHelpers.readExact(fd: fd, count: 4)
            let packetLen = (UInt32(lengthBytes[0]) << 24)
                | (UInt32(lengthBytes[1]) << 16)
                | (UInt32(lengthBytes[2]) << 8)
                | UInt32(lengthBytes[3])
            guard packetLen >= 16, packetLen <= 512 * 1024, (packetLen % 16) == 0 else {
                throw SSHProtocolError.invalidPacket(L10n.t("GCM 数据包长度或对齐非法: \(packetLen)", "Invalid GCM packet length or alignment: \(packetLen)"))
            }
            let ciphertext = try SocketHelpers.readExact(fd: fd, count: Int(packetLen))
            let tag = try SocketHelpers.readExact(fd: fd, count: 16)

            let nonce = try AES.GCM.Nonce(data: Data(iv))
            incrementGCMNonce()
            let box = try AES.GCM.SealedBox(nonce: nonce, ciphertext: ciphertext, tag: tag)
            let plaintext = try AES.GCM.open(box, using: SymmetricKey(data: key), authenticating: lengthBytes)

            let padLen = Int(plaintext[0])
            let payloadLen = Int(packetLen) - 1 - padLen
            guard padLen >= 4, payloadLen >= 0 else {
                throw SSHProtocolError.invalidPacket(L10n.t("GCM padding 长度非法: \(padLen)", "Invalid GCM padding length: \(padLen)"))
            }
            return plaintext.subdata(in: 1..<(1 + payloadLen))
        } else {
            let firstBlockEnc = try SocketHelpers.readExact(fd: fd, count: 16)
            let firstBlock = try ctrUpdate(firstBlockEnc)
            let packetLen = (UInt32(firstBlock[0]) << 24)
                | (UInt32(firstBlock[1]) << 16)
                | (UInt32(firstBlock[2]) << 8)
                | UInt32(firstBlock[3])
            guard packetLen >= 12, packetLen <= 512 * 1024, ((4 + packetLen) % 16) == 0 else {
                throw SSHProtocolError.invalidPacket(L10n.t("CTR 数据包长度或对齐非法: \(packetLen)", "Invalid CTR packet length or alignment: \(packetLen)"))
            }
            let remainingEncLen = Int(4 + packetLen) - 16
            guard remainingEncLen >= 0 else {
                throw SSHProtocolError.invalidPacket(L10n.t("CTR 块长度异常", "Invalid CTR block length"))
            }
            let remainingDec = remainingEncLen > 0
                ? try ctrUpdate(try SocketHelpers.readExact(fd: fd, count: remainingEncLen))
                : Data()

            var unencrypted = Data(capacity: 4 + Int(packetLen))
            unencrypted.append(firstBlock)
            unencrypted.append(remainingDec)

            let macLen = mac?.digestLength ?? 32
            let receivedMAC = try SocketHelpers.readExact(fd: fd, count: macLen)
            let expectedMAC = computeMAC(seq: seq, unencryptedPacket: unencrypted)
            guard ConstantTime.equals(receivedMAC, expectedMAC) else {
                throw SSHProtocolError.cryptoError(L10n.t("HMAC 校验失败", "HMAC verification failed"))
            }

            let padLen = Int(unencrypted[4])
            let payloadLen = Int(packetLen) - 1 - padLen
            guard padLen >= 4, payloadLen >= 0 else {
                throw SSHProtocolError.invalidPacket(L10n.t("CTR padding 长度非法: \(padLen)", "Invalid CTR padding length: \(padLen)"))
            }
            return unencrypted.subdata(in: 5..<(5 + payloadLen))
        }
    }
}

/// RFC 4253 Section 7.2 密钥派生函数（SHA-256）
public enum SSHKeyDerivation {
    public static func deriveKey(
        sharedSecretMPInt: Data,
        exchangeHash: Data,
        letter: UInt8,
        sessionID: Data,
        length: Int
    ) -> Data {
        var result = Data()
        var firstInput = Data()
        firstInput.append(sharedSecretMPInt)
        firstInput.append(exchangeHash)
        firstInput.append(letter)
        firstInput.append(sessionID)

        var lastBlock = Data(SHA256.hash(data: firstInput))
        result.append(lastBlock)

        while result.count < length {
            var nextInput = Data()
            nextInput.append(sharedSecretMPInt)
            nextInput.append(exchangeHash)
            nextInput.append(result)
            lastBlock = Data(SHA256.hash(data: nextInput))
            result.append(lastBlock)
        }
        return result.prefix(length)
    }
}
