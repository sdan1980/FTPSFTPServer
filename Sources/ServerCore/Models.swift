import Foundation

public enum AccessPermission: String, Codable, CaseIterable, Identifiable {
    case readOnly = "readOnly"
    case uploadOnly = "uploadOnly"
    case readWrite = "readWrite"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .readOnly:
            return L10n.t("只读（仅允许下载）", "Read-Only (Download Only)")
        case .uploadOnly:
            return L10n.t("仅上传（可下载与新建，禁止覆盖/删除）", "Upload-Only (Download & Create, No Overwrite/Delete)")
        case .readWrite:
            return L10n.t("完全读写（下载/上传/重命名/删除）", "Read & Write (Download / Upload / Rename / Delete)")
        }
    }

    public var shortName: String {
        switch self {
        case .readOnly: return L10n.t("只读", "Read-Only")
        case .uploadOnly: return L10n.t("仅上传", "Upload-Only")
        case .readWrite: return L10n.t("完全读写", "Read & Write")
        }
    }
}

public enum ServerProtocol: String, Codable {
    case ftp = "FTP"
    case sftp = "SFTP"
}

public struct NetworkInterfaceInfo: Identifiable, Equatable, Hashable {
    public let id: String
    public let bsdName: String
    public let displayName: String
    public let ipAddress: String
    public let isVPN: Bool

    public init(bsdName: String, displayName: String, ipAddress: String, isVPN: Bool = false) {
        self.id = "\(bsdName)-\(ipAddress)"
        self.bsdName = bsdName
        self.displayName = displayName
        self.ipAddress = ipAddress
        self.isVPN = isVPN
    }

    public var label: String {
        "\(displayName) (\(bsdName)) — \(ipAddress)"
    }
}

public struct DirectoryPreset: Codable, Identifiable, Equatable {
    public let id: UUID
    public var name: String
    public var path: String
    public var permission: AccessPermission

    public init(id: UUID = UUID(), name: String, path: String, permission: AccessPermission) {
        self.id = id
        self.name = name
        self.path = path
        self.permission = permission
    }
}

public struct ServerConfig: Codable, Equatable {
    public var rootDirectory: String
    public var permission: AccessPermission

    public var enableFTP: Bool
    public var ftpPort: UInt16
    public var ftpPassivePortStart: UInt16
    public var ftpPassivePortEnd: UInt16
    public var ftpAllowAnonymous: Bool

    public var enableSFTP: Bool
    public var sftpPort: UInt16
    public var sftpAllowAnonymous: Bool

    public var username: String
    public var password: String
    public var authorizedPublicKeys: String

    /// "0.0.0.0" 表示监听所有网卡，否则绑定到指定 IPv4 地址
    public var bindAddress: String
    public var preventSleep: Bool
    public var enableBonjour: Bool

    /// 限速设置（MB/s，0 表示不限速）
    public var maxDownloadSpeedMBps: Double
    public var maxUploadSpeedMBps: Double

    public init(
        rootDirectory: String,
        permission: AccessPermission,
        enableFTP: Bool,
        ftpPort: UInt16,
        ftpPassivePortStart: UInt16,
        ftpPassivePortEnd: UInt16,
        ftpAllowAnonymous: Bool,
        enableSFTP: Bool,
        sftpPort: UInt16,
        sftpAllowAnonymous: Bool,
        username: String,
        password: String,
        authorizedPublicKeys: String,
        bindAddress: String,
        preventSleep: Bool,
        enableBonjour: Bool,
        maxDownloadSpeedMBps: Double = 0,
        maxUploadSpeedMBps: Double = 0
    ) {
        self.rootDirectory = rootDirectory
        self.permission = permission
        self.enableFTP = enableFTP
        self.ftpPort = ftpPort
        self.ftpPassivePortStart = ftpPassivePortStart
        self.ftpPassivePortEnd = ftpPassivePortEnd
        self.ftpAllowAnonymous = ftpAllowAnonymous
        self.enableSFTP = enableSFTP
        self.sftpPort = sftpPort
        self.sftpAllowAnonymous = sftpAllowAnonymous
        self.username = username
        self.password = password
        self.authorizedPublicKeys = authorizedPublicKeys
        self.bindAddress = bindAddress
        self.preventSleep = preventSleep
        self.enableBonjour = enableBonjour
        self.maxDownloadSpeedMBps = maxDownloadSpeedMBps
        self.maxUploadSpeedMBps = maxUploadSpeedMBps
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let def = Self.defaultConfig()
        rootDirectory = (try? c.decode(String.self, forKey: .rootDirectory)) ?? def.rootDirectory
        permission = (try? c.decode(AccessPermission.self, forKey: .permission)) ?? def.permission
        enableFTP = (try? c.decode(Bool.self, forKey: .enableFTP)) ?? def.enableFTP
        ftpPort = (try? c.decode(UInt16.self, forKey: .ftpPort)) ?? def.ftpPort
        ftpPassivePortStart = (try? c.decode(UInt16.self, forKey: .ftpPassivePortStart)) ?? def.ftpPassivePortStart
        ftpPassivePortEnd = (try? c.decode(UInt16.self, forKey: .ftpPassivePortEnd)) ?? def.ftpPassivePortEnd
        ftpAllowAnonymous = (try? c.decode(Bool.self, forKey: .ftpAllowAnonymous)) ?? def.ftpAllowAnonymous
        enableSFTP = (try? c.decode(Bool.self, forKey: .enableSFTP)) ?? def.enableSFTP
        sftpPort = (try? c.decode(UInt16.self, forKey: .sftpPort)) ?? def.sftpPort
        sftpAllowAnonymous = (try? c.decode(Bool.self, forKey: .sftpAllowAnonymous)) ?? false
        username = (try? c.decode(String.self, forKey: .username)) ?? def.username
        password = (try? c.decode(String.self, forKey: .password)) ?? def.password
        authorizedPublicKeys = (try? c.decode(String.self, forKey: .authorizedPublicKeys)) ?? ""
        bindAddress = (try? c.decode(String.self, forKey: .bindAddress)) ?? "0.0.0.0"
        preventSleep = (try? c.decode(Bool.self, forKey: .preventSleep)) ?? true
        enableBonjour = (try? c.decode(Bool.self, forKey: .enableBonjour)) ?? true
        maxDownloadSpeedMBps = (try? c.decode(Double.self, forKey: .maxDownloadSpeedMBps)) ?? 0
        maxUploadSpeedMBps = (try? c.decode(Double.self, forKey: .maxUploadSpeedMBps)) ?? 0
    }

    public static func defaultConfig() -> ServerConfig {
        let downloadsPath = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first?.path
            ?? (NSHomeDirectory() + "/Downloads")
        return ServerConfig(
            rootDirectory: downloadsPath,
            permission: .readOnly,
            enableFTP: true,
            ftpPort: 21,
            ftpPassivePortStart: 50000,
            ftpPassivePortEnd: 50100,
            ftpAllowAnonymous: false,
            enableSFTP: true,
            sftpPort: 22,
            sftpAllowAnonymous: false,
            username: "share",
            password: Self.generateRandomPassword(length: 8),
            authorizedPublicKeys: "",
            bindAddress: "0.0.0.0",
            preventSleep: true,
            enableBonjour: true
        )
    }

    public static func generateRandomPassword(length: Int = 8) -> String {
        let chars = Array("abcdefghjkmnpqrstuvwxyz23456789ABCDEFGHJKLMNPQRSTUVWXYZ")
        var result = ""
        result.reserveCapacity(length)
        for _ in 0..<length {
            if let c = chars.randomElement() {
                result.append(c)
            }
        }
        return result
    }
}

public struct ActiveConnectionInfo: Identifiable, Equatable {
    public let id: UUID
    public let protocolType: ServerProtocol
    public let remoteAddress: String
    public var username: String
    public let connectedAt: Date
    public var currentFile: String?
    public var bytesSent: UInt64
    public var bytesReceived: UInt64

    public init(
        id: UUID = UUID(),
        protocolType: ServerProtocol,
        remoteAddress: String,
        username: String = L10n.t("未登录", "Not logged in"),
        connectedAt: Date = Date(),
        currentFile: String? = nil,
        bytesSent: UInt64 = 0,
        bytesReceived: UInt64 = 0
    ) {
        self.id = id
        self.protocolType = protocolType
        self.remoteAddress = remoteAddress
        self.username = username
        self.connectedAt = connectedAt
        self.currentFile = currentFile
        self.bytesSent = bytesSent
        self.bytesReceived = bytesReceived
    }
}

public struct TrafficSnapshot: Equatable {
    public let activeConnections: [ActiveConnectionInfo]
    /// 服务端发送给客户端的速率（客户端下载速度，B/s）
    public let downloadSpeedBps: Double
    /// 客户端上传到服务端的速率（客户端上传速度，B/s）
    public let uploadSpeedBps: Double
    public let totalDownloadedBytes: UInt64
    public let totalUploadedBytes: UInt64

    public static let empty = TrafficSnapshot(
        activeConnections: [],
        downloadSpeedBps: 0,
        uploadSpeedBps: 0,
        totalDownloadedBytes: 0,
        totalUploadedBytes: 0
    )
}

public enum LogLevel: String {
    case info = "INFO"
    case warning = "WARN"
    case error = "ERROR"
}

public struct LogEntry: Identifiable, Equatable {
    public let id: UUID
    public let timestamp: Date
    public let level: LogLevel
    public let source: String
    public let message: String

    public init(id: UUID = UUID(), timestamp: Date = Date(), level: LogLevel, source: String, message: String) {
        self.id = id
        self.timestamp = timestamp
        self.level = level
        self.source = source
        self.message = message
    }
}

public enum ServiceStatus: Equatable {
    case stopped
    case starting
    case running
    case error(String)

    public var isRunning: Bool {
        if case .running = self { return true }
        return false
    }

    public var displayText: String {
        switch self {
        case .stopped: return L10n.t("已停止", "Stopped")
        case .starting: return L10n.t("启动中...", "Starting...")
        case .running: return L10n.t("运行中", "Running")
        case .error(let msg): return L10n.t("启动失败：\(msg)", "Start failed: \(msg)")
        }
    }
}

public enum ByteFormatting {
    public static func formatSpeed(_ bps: Double) -> String {
        if bps < 1024 {
            return String(format: "%.0f B/s", bps)
        } else if bps < 1024 * 1024 {
            return String(format: "%.1f KB/s", bps / 1024.0)
        } else if bps < 1024 * 1024 * 1024 {
            return String(format: "%.2f MB/s", bps / (1024.0 * 1024.0))
        } else {
            return String(format: "%.2f GB/s", bps / (1024.0 * 1024.0 * 1024.0))
        }
    }

    public static func formatBytes(_ bytes: UInt64) -> String {
        let val = Double(bytes)
        if val < 1024 {
            return "\(bytes) B"
        } else if val < 1024 * 1024 {
            return String(format: "%.1f KB", val / 1024.0)
        } else if val < 1024 * 1024 * 1024 {
            return String(format: "%.2f MB", val / (1024.0 * 1024.0))
        } else {
            return String(format: "%.2f GB", val / (1024.0 * 1024.0 * 1024.0))
        }
    }
}

/// 接入 URL 与命令构造器（P1-6：对用户名与密码做标准 Percent-Encoding，防止 @ : / # % 空格破坏 URL）
public enum ConnectionURLBuilder {
    private static let credentialAllowed: CharacterSet = {
        var set = CharacterSet.urlUserAllowed
        set.remove(charactersIn: "@:/?#%[]!$&'()*+,;=")
        return set
    }()

    public static func encodeCredential(_ raw: String) -> String {
        raw.addingPercentEncoding(withAllowedCharacters: credentialAllowed) ?? raw
    }

    public static func ftpAddress(ip: String, port: UInt16, username: String, allowAnonymous: Bool) -> String {
        if allowAnonymous {
            return port == 21 ? "ftp://\(ip)" : "ftp://\(ip):\(port)"
        }
        let userPart = username.isEmpty ? "" : "\(encodeCredential(username))@"
        return port == 21 ? "ftp://\(userPart)\(ip)" : "ftp://\(userPart)\(ip):\(port)"
    }

    public static func sftpAddress(ip: String, port: UInt16, username: String, allowAnonymous: Bool) -> String {
        if allowAnonymous {
            return port == 22 ? "sftp://\(ip)" : "sftp://\(ip):\(port)"
        }
        let userPart = username.isEmpty ? "" : "\(encodeCredential(username))@"
        return port == 22 ? "sftp://\(userPart)\(ip)" : "sftp://\(userPart)\(ip):\(port)"
    }

    private static let shellSafeTargetAllowed: CharacterSet = {
        var set = CharacterSet.alphanumerics
        set.insert(charactersIn: "._-@:")
        return set
    }()

    private static func shellQuoteIfNeeded(_ value: String) -> String {
        if !value.isEmpty && value.unicodeScalars.allSatisfy({ shellSafeTargetAllowed.contains($0) }) {
            return value
        }
        return "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    public static func sftpCommand(ip: String, port: UInt16, username: String, allowAnonymous: Bool) -> String {
        let target: String
        if allowAnonymous {
            target = shellQuoteIfNeeded(ip)
        } else {
            let user = username.isEmpty ? "share" : username
            target = shellQuoteIfNeeded("\(user)@\(ip)")
        }
        return port == 22 ? "sftp \(target)" : "sftp -P \(port) \(target)"
    }

    public static func qrPayload(
        ip: String,
        port: UInt16,
        proto: ServerProtocol,
        username: String,
        password: String,
        allowAnonymous: Bool
    ) -> String {
        let scheme = (proto == .ftp) ? "ftp" : "sftp"
        if allowAnonymous {
            return "\(scheme)://\(ip):\(port)"
        }
        let u = encodeCredential(username)
        let p = encodeCredential(password)
        return "\(scheme)://\(u):\(p)@\(ip):\(port)"
    }
}
