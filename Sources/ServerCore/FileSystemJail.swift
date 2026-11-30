import Foundation

public struct ResolvedJailPath {
    public let virtualPath: String
    public let realURL: URL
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
                userInfo: [NSLocalizedDescriptionKey: "共享目录不存在或不是文件夹：\(rootDirectory)"]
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

    // MARK: - 虚拟路径规范化与越权防护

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

    /// 将客户端传入的路径安全映射到真实文件系统路径，拦截任何 ../ 或软链接逃逸。
    public func resolve(_ rawPath: String, relativeTo currentVirtualDir: String = "/") -> ResolvedJailPath? {
        let normalizedVirtual = normalizeVirtualPath(rawPath, relativeTo: currentVirtualDir)
        let relativePart = normalizedVirtual == "/" ? "" : String(normalizedVirtual.dropFirst())
        let candidateURL = relativePart.isEmpty
            ? rootURL
            : rootURL.appendingPathComponent(relativePart).standardizedFileURL

        if FileManager.default.fileExists(atPath: candidateURL.path) {
            let realTarget = candidateURL.resolvingSymlinksInPath().standardizedFileURL
            guard isInsideRoot(realTarget.path) else {
                return nil
            }
            return ResolvedJailPath(virtualPath: normalizedVirtual, realURL: realTarget)
        } else {
            // 文件尚未创建时，向上查找最近存在的父目录并验证其真实路径不越界
            var probe = candidateURL.deletingLastPathComponent()
            var missingTail: [String] = [candidateURL.lastPathComponent]
            while !FileManager.default.fileExists(atPath: probe.path) {
                let name = probe.lastPathComponent
                let parent = probe.deletingLastPathComponent()
                if parent.path == probe.path {
                    return nil
                }
                missingTail.insert(name, at: 0)
                probe = parent
            }
            let realAncestor = probe.resolvingSymlinksInPath().standardizedFileURL
            guard isInsideRoot(realAncestor.path) else {
                return nil
            }
            var finalURL = realAncestor
            for part in missingTail {
                finalURL.appendPathComponent(part)
            }
            guard isInsideRoot(finalURL.standardizedFileURL.path) else {
                return nil
            }
            return ResolvedJailPath(virtualPath: normalizedVirtual, realURL: finalURL.standardizedFileURL)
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

    private static func formatUnixListDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        let sixMonths: TimeInterval = 180 * 24 * 3600
        if abs(date.timeIntervalSinceNow) > sixMonths {
            formatter.dateFormat = "MMM dd  yyyy"
        } else {
            formatter.dateFormat = "MMM dd HH:mm"
        }
        return formatter.string(from: date)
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
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMddHHmmss"
        let modify = formatter.string(from: modDate)
        return "type=\(typeStr);size=\(size);modify=\(modify); \(name)"
    }
}
