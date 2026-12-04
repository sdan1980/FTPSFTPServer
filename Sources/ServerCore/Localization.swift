import Foundation

/// 应用显示语言偏好（支持跟随 macOS 系统语言或手动实时切换）
public enum AppLanguage: String, Codable, CaseIterable, Identifiable {
    case system = "system"
    case zhHans = "zh-Hans"
    case en = "en"

    public var id: String { rawValue }

    /// 供切换菜单显示的语言名称（具体语言保持原生名称，方便误切换时识别）
    public var menuDisplayName: String {
        switch self {
        case .system:
            return L10n.t("跟随系统", "Follow System")
        case .zhHans:
            return "简体中文"
        case .en:
            return "English"
        }
    }

    /// 顶部紧凑按钮的简短标签
    public var shortBadge: String {
        switch self {
        case .system:
            return L10n.isChinese ? "自动" : "Auto"
        case .zhHans:
            return "中文"
        case .en:
            return "EN"
        }
    }
}

/// 轻量级、线程安全、零第三方依赖的原生多语言引擎（兼容 Swift 5.3+ 与 Swift 6）
public enum L10n {
    public static let defaultsKey = "FTPSFTPServer.AppLanguage"
    public static let languageDidChangeNotification = Notification.Name("FTPSFTPServer.AppLanguageDidChange")

    private static let lock = NSLock()
    private static var _preference: AppLanguage = {
        if let raw = UserDefaults.standard.string(forKey: defaultsKey),
           let parsed = AppLanguage(rawValue: raw) {
            return parsed
        }
        return .system
    }()

    /// 当前用户配置的语言偏好（system / zh-Hans / en）
    public static var preference: AppLanguage {
        lock.lock()
        let val = _preference
        lock.unlock()
        return val
    }

    /// 根据语言偏好与系统首选语言列表解析实际生效语言（纯函数，便于单元测试）
    public static func resolveEffectiveLanguage(
        for preference: AppLanguage,
        preferredLanguages: [String] = Locale.preferredLanguages
    ) -> AppLanguage {
        switch preference {
        case .zhHans:
            return .zhHans
        case .en:
            return .en
        case .system:
            if let first = preferredLanguages.first?.lowercased(), first.hasPrefix("zh") {
                return .zhHans
            }
            return .en
        }
    }

    /// 当前实际生效的语言（只会返回 .zhHans 或 .en）
    public static var effectiveLanguage: AppLanguage {
        resolveEffectiveLanguage(for: preference)
    }

    /// 当前是否以简体中文显示
    public static var isChinese: Bool {
        effectiveLanguage == .zhHans
    }

    /// 更新语言偏好并通知界面热刷新（无需重启应用）
    public static func setPreference(_ language: AppLanguage, persist: Bool = true) {
        lock.lock()
        let changed = (_preference != language)
        _preference = language
        lock.unlock()

        if persist {
            UserDefaults.standard.set(language.rawValue, forKey: defaultsKey)
        }

        if changed {
            if Thread.isMainThread {
                NotificationCenter.default.post(name: languageDidChangeNotification, object: language)
            } else {
                DispatchQueue.main.async {
                    NotificationCenter.default.post(name: languageDidChangeNotification, object: language)
                }
            }
        }
    }

    /// 返回当前生效语言对应的文案
    @inline(__always)
    public static func t(_ zh: String, _ en: String) -> String {
        isChinese ? zh : en
    }

    /// 兼容英文单复数差异的便捷辅助方法
    @inline(__always)
    public static func plural(_ count: Int, zh: String, enSingular: String, enPlural: String) -> String {
        if isChinese {
            return zh
        }
        return count == 1 ? enSingular : enPlural
    }
}
