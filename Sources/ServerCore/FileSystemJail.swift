import Foundation
import Darwin

public struct ResolvedJailPath {
    public let virtualPath: String
    public let realURL: URL
}

public enum JailRemovalError: LocalizedError {
    case isDirectory
    case notDirectory
    case notEmpty
    case notFound
    case permissionDenied
    case systemError(Int32)

    public var errorDescription: String? {
        switch self {
        case .isDirectory: return L10n.t("目标是目录，不能作为文件删除", "Target is a directory and cannot be removed as a file")
        case .notDirectory: return L10n.t("目标不是目录", "Target is not a directory")
        case .notEmpty: return L10n.t("目录非空，禁止直接删除", "Directory is not empty")
        case .notFound: return L10n.t("目标不存在", "Target does not exist")
        case .permissionDenied: return L10n.t("权限不足", "Permission denied")
        case .systemError(let err): return String(cString: strerror(err))
        }
    }
}

public final class FileSystemJail {
    public let rootURL: URL
    public let rootRealPath: String
    public let permission: AccessPermission

    public init(rootDirectory: String, permission: AccessPermission) throws {
        let expanded = (rootDirectory as NSString).expandingTildeInPath
        let rawURL = URL(fileURLWithPath: expanded, isDirectory: true).standardizedFileURL
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: rawURL.path, isDirectory: &isDir), isDir.boolValue else {
            throw NSError(
                domain: "FileSystemJail",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: L10n.t("共享目录不存在或不是文件夹：\(rootDirectory)", "Shared directory does not exist or is not a folder: \(rootDirectory)")]
            )
        }
        let resolved = rawURL.resolvingSymlinksInPath().standardizedFileURL
        self.rootURL = resolved
        self.rootRealPath = resolved.path.hasSuffix("/") && resolved.path.count > 1
            ? String(resolved.path.dropLast())
            : resolved.path
        self.permission = permission
    }

    // MARK: - 权限判断

    public var canRead: Bool { true }

    public func canWrite(targetExists: Bool) -> Bool {
        switch permission {
        case .readOnly:
            return false
        case .uploadOnly:
            return !targetExists
        case .readWrite:
            return true
        }
    }

    public var canCreateDirectory: Bool {
        permission == .uploadOnly || permission == .readWrite
    }

    public var canDeleteOrRename: Bool {
        permission == .readWrite
    }

    // MARK: - 虚拟路径规范化与越权防护（含悬空软链接拦截）

    public func normalizeVirtualPath(_ path: String, relativeTo currentVirtualDir: String = "/") -> String {
        let combined: String
        if path.isEmpty || path == "." {
            combined = currentVirtualDir
        } else if path.hasPrefix("/") {
            combined = path
        } else {
            let base = currentVirtualDir.hasSuffix("/") ? currentVirtualDir : currentVirtualDir + "/"
            combined = base + path
        }

        var parts: [String] = []
        for component in combined.split(separator: "/") {
            if component.isEmpty || component == "." {
                continue
            } else if component == ".." {
                if !parts.isEmpty {
                    parts.removeLast()
                }
            } else {
                parts.append(String(component))
            }
        }
        return parts.isEmpty ? "/" : "/" + parts.joined(separator: "/")
    }

    /// 将客户端传入的路径安全映射到真实文件系统路径：
    /// 逐级使用 lstat 检查每一段路径，彻底拦截 ../ 穿越、越界软链接与悬空软链接（dangling symlink）。
    public func resolve(_ rawPath: String, relativeTo currentVirtualDir: String = "/") -> ResolvedJailPath? {
        // 拒绝包含 NUL 字节的畸形路径
        if rawPath.contains("\0") {
            return nil
        }

        let normalizedVirtual = normalizeVirtualPath(rawPath, relativeTo: currentVirtualDir)
        if normalizedVirtual == "/" {
            return ResolvedJailPath(virtualPath: "/", realURL: rootURL)
        }

        let components = normalizedVirtual.dropFirst().split(separator: "/").map { String($0) }
        var currentURL = rootURL
        var missingMode = false

        for comp in components {
            let nextURL = currentURL.appendingPathComponent(comp)
            if missingMode {
                currentURL = nextURL
                continue
            }

            var lst = stat()
            let lres = lstat(nextURL.path, &lst)
            if lres == 0 {
                let isSymlink = (lst.st_mode & S_IFMT) == S_IFLNK
                if isSymlink {
                    // 校验软链接目标是否存在；悬空软链接一律拒绝，防止经悬空软链接在目录外创建文件
                    var targetSt = stat()
                    guard stat(nextURL.path, &targetSt) == 0 else {
                        return nil
                    }
                    let realTarget = nextURL.resolvingSymlinksInPath().standardizedFileURL
                    guard isInsideRoot(realTarget.path) else {
                        return nil
                    }
                    currentURL = realTarget
                } else {
                    currentURL = nextURL
                }
            } else if errno == ENOENT {
                // 此组件尚不存在，后续组件均处于待创建状态；前置祖先已全部校验在根目录内
                missingMode = true
                currentURL = nextURL
            } else {
                return nil
            }
        }

        let finalURL = currentURL.standardizedFileURL
        guard isInsideRoot(finalURL.path) else {
            return nil
        }
        return ResolvedJailPath(virtualPath: normalizedVirtual, realURL: finalURL)
    }

    /// 严格仅删除普通文件或软链接（绝不递归删除目录）
    public func removeFileOnly(at url: URL) throws {
        guard isInsideRoot(url.path), url.path != rootRealPath else {
            throw JailRemovalError.permissionDenied
        }
        var lst = stat()
        guard lstat(url.path, &lst) == 0 else {
            throw errno == ENOENT ? JailRemovalError.notFound : JailRemovalError.systemError(errno)
        }
        if (lst.st_mode & S_IFMT) == S_IFDIR {
            throw JailRemovalError.isDirectory
        }
        guard Darwin.unlink(url.path) == 0 else {
            let err = errno
            if err == EACCES || err == EPERM { throw JailRemovalError.permissionDenied }
            if err == ENOENT { throw JailRemovalError.notFound }
            throw JailRemovalError.systemError(err)
        }
    }

    /// 严格仅删除空目录（调用 POSIX rmdir，绝不递归清空非空目录）
    public func removeEmptyDirectoryOnly(at url: URL) throws {
        guard isInsideRoot(url.path), url.path != rootRealPath else {
            throw JailRemovalError.permissionDenied
        }
        var lst = stat()
        guard lstat(url.path, &lst) == 0 else {
            throw errno == ENOENT ? JailRemovalError.notFound : JailRemovalError.systemError(errno)
        }
        guard (lst.st_mode & S_IFMT) == S_IFDIR else {
            throw JailRemovalError.notDirectory
        }
        guard Darwin.rmdir(url.path) == 0 else {
            let err = errno
            if err == ENOTEMPTY || err == EEXIST { throw JailRemovalError.notEmpty }
            if err == EACCES || err == EPERM { throw JailRemovalError.permissionDenied }
            if err == ENOENT { throw JailRemovalError.notFound }
            throw JailRemovalError.systemError(err)
        }
    }

    private func isInsideRoot(_ path: String) -> Bool {
        let clean = path.hasSuffix("/") && path.count > 1 ? String(path.dropLast()) : path
        if rootRealPath == "/" {
            return true
        }
        return clean == rootRealPath || clean.hasPrefix(rootRealPath + "/")
    }

    // MARK: - 列表辅助

    public static func unixListLine(for url: URL, displayName: String? = nil) -> String? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path) else {
            return nil
        }
        let name = displayName ?? url.lastPathComponent
        let fileType = (attrs[.type] as? FileAttributeType) ?? .typeRegular
        let isDir = fileType == .typeDirectory
        let isSymlink = fileType == .typeSymbolicLink
        let posix = (attrs[.posixPermissions] as? NSNumber)?.intValue ?? (isDir ? 0o755 : 0o644)
        let size = (attrs[.size] as? NSNumber)?.uint64Value ?? 0
        let modDate = (attrs[.modificationDate] as? Date) ?? Date()

        let typeChar: Character = isDir ? "d" : (isSymlink ? "l" : "-")
        let perms = formatPermissions(posix)
        let dateStr = formatUnixListDate(modDate)

        return "\(typeChar)\(perms) 1 owner group \(String(format: "%12llu", size)) \(dateStr) \(name)"
    }

    public static func formatPermissions(_ mode: Int) -> String {
        let flags: [(Int, Character)] = [
            (0o400, "r"), (0o200, "w"), (0o100, "x"),
            (0o040, "r"), (0o020, "w"), (0o010, "x"),
            (0o004, "r"), (0o002, "w"), (0o001, "x")
        ]
        return String(flags.map { (mode & $0.0) != 0 ? $0.1 : "-" })
    }

    private static func threadLocalFormatter(key: String, format: String, utc: Bool = false) -> DateFormatter {
        let dict = Thread.current.threadDictionary
        if let cached = dict[key] as? DateFormatter {
            return cached
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        if utc {
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
        }
        formatter.dateFormat = format
        dict[key] = formatter
        return formatter
    }

    public static func formatUTCCompactTimestamp(_ date: Date) -> String {
        let formatter = threadLocalFormatter(
            key: "com.ftpsftpserver.fmt.utcCompact",
            format: "yyyyMMddHHmmss",
            utc: true
        )
        return formatter.string(from: date)
    }

    private static func formatUnixListDate(_ date: Date) -> String {
        let sixMonths: TimeInterval = 180 * 24 * 3600
        if abs(date.timeIntervalSinceNow) > sixMonths {
            let fmt = threadLocalFormatter(
                key: "com.ftpsftpserver.fmt.unixOld",
                format: "MMM dd  yyyy"
            )
            return fmt.string(from: date)
        } else {
            let fmt = threadLocalFormatter(
                key: "com.ftpsftpserver.fmt.unixRecent",
                format: "MMM dd HH:mm"
            )
            return fmt.string(from: date)
        }
    }

    public static func mlsdFacts(for url: URL, displayName: String? = nil) -> String? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path) else {
            return nil
        }
        let name = displayName ?? url.lastPathComponent
        let fileType = (attrs[.type] as? FileAttributeType) ?? .typeRegular
        let typeStr = fileType == .typeDirectory ? "dir" : "file"
        let size = (attrs[.size] as? NSNumber)?.uint64Value ?? 0
        let modDate = (attrs[.modificationDate] as? Date) ?? Date()
        let modify = formatUTCCompactTimestamp(modDate)
        return "type=\(typeStr);size=\(size);modify=\(modify); \(name)"
    }
}
