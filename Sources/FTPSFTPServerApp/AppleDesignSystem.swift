import SwiftUI
import AppKit

// MARK: - 原生 macOS 毛玻璃材质桥接（兼容 macOS 11+ / Swift 5.3+）

public struct VisualEffectBackground: NSViewRepresentable {
    public let material: NSVisualEffectView.Material
    public let blendingMode: NSVisualEffectView.BlendingMode
    public let state: NSVisualEffectView.State

    public init(
        material: NSVisualEffectView.Material,
        blendingMode: NSVisualEffectView.BlendingMode = .behindWindow,
        state: NSVisualEffectView.State = .followsWindowActiveState
    ) {
        self.material = material
        self.blendingMode = blendingMode
        self.state = state
    }

    public func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = blendingMode
        view.state = state
        return view
    }

    public func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = material
        nsView.blendingMode = blendingMode
        nsView.state = state
    }
}

// MARK: - Apple macOS HIG 语义色与间距常量

public enum HIGTheme {
    public static let cardCornerRadius: CGFloat = 10
    public static let controlCornerRadius: CGFloat = 6
    public static let sidebarWidth: CGFloat = 212
    public static let pagePadding: CGFloat = 20

    public static var canvasBackground: Color {
        Color(NSColor.windowBackgroundColor)
    }

    public static var cardBackground: Color {
        Color(NSColor.controlBackgroundColor)
    }

    public static var subtleFill: Color {
        Color(NSColor.quaternaryLabelColor).opacity(0.35)
    }

    public static var hairlineBorder: Color {
        Color(NSColor.separatorColor).opacity(0.6)
    }
}

// MARK: - Apple System Settings 风格分组表单容器（Grouped Inset Card）

public struct HIGSection<Content: View>: View {
    public let title: String
    public let footer: String?
    private let content: Content

    public init(title: String, footer: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.footer = footer
        self.content = content()
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !title.isEmpty {
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(.secondary)
                    .padding(.horizontal, 4)
            }

            VStack(alignment: .leading, spacing: 0) {
                content
            }
            .background(HIGTheme.cardBackground)
            .cornerRadius(HIGTheme.cardCornerRadius)
            .overlay(
                RoundedRectangle(cornerRadius: HIGTheme.cardCornerRadius)
                    .stroke(HIGTheme.hairlineBorder, lineWidth: 0.75)
            )

            if let footerText = footer, !footerText.isEmpty {
                Text(footerText)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .padding(.horizontal, 4)
            }
        }
    }
}

// MARK: - macOS 标准两栏表单行（左标题/副标题，右交互控件）

public struct HIGSettingRow<Control: View>: View {
    public let title: String
    public let subtitle: String?
    public let icon: String?
    public let iconColor: Color
    private let control: Control

    public init(
        title: String,
        subtitle: String? = nil,
        icon: String? = nil,
        iconColor: Color = .accentColor,
        @ViewBuilder control: () -> Control
    ) {
        self.title = title
        self.subtitle = subtitle
        self.icon = icon
        self.iconColor = iconColor
        self.control = control()
    }

    public var body: some View {
        HStack(alignment: .center, spacing: 12) {
            if let symbol = icon {
                ZStack {
                    RoundedRectangle(cornerRadius: 6)
                        .fill(iconColor.opacity(0.14))
                        .frame(width: 26, height: 26)
                    Image(systemName: symbol)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(iconColor)
                }
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13, weight: .regular))
                    .foregroundColor(.primary)
                if let sub = subtitle, !sub.isEmpty {
                    Text(sub)
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Spacer(minLength: 12)

            control
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }
}

// MARK: - 组内标准细分隔线（遵循 HIG 左侧留白）

public struct HIGDivider: View {
    public let leadingInset: CGFloat

    public init(leadingInset: CGFloat = 14) {
        self.leadingInset = leadingInset
    }

    public var body: some View {
        Divider()
            .padding(.leading, leadingInset)
    }
}

// MARK: - 语义状态胶囊徽章（Status Pill / Protocol Tag）

public struct HIGStatusBadge: View {
    public let text: String
    public let color: Color
    public let showDot: Bool

    public init(text: String, color: Color, showDot: Bool = true) {
        self.text = text
        self.color = color
        self.showDot = showDot
    }

    public var body: some View {
        HStack(spacing: 5) {
            if showDot {
                Circle()
                    .fill(color)
                    .frame(width: 7, height: 7)
            }
            Text(text)
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(color)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(color.opacity(0.12))
        .cornerRadius(12)
    }
}

// MARK: - 语义提示横幅（Notice / Warning Banner）

public struct HIGBanner: View {
    public let icon: String
    public let tint: Color
    public let text: String

    public init(icon: String, tint: Color, text: String) {
        self.icon = icon
        self.tint = tint
        self.text = text
    }

    public var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(tint)
                .padding(.top, 1)
            Text(text)
                .font(.caption)
                .foregroundColor(Color.primary.opacity(0.88))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(tint.opacity(0.10))
        .cornerRadius(8)
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(tint.opacity(0.28), lineWidth: 0.75)
        )
    }
}

// MARK: - 主操作 CTA 按钮（带细腻悬停与禁用态反馈）

public struct HIGPrimaryButton: View {
    public let title: String
    public let icon: String
    public let tint: Color
    public let isLoading: Bool
    public let isDisabled: Bool
    public let action: () -> Void

    @State private var isHovered: Bool = false

    public init(
        title: String,
        icon: String,
        tint: Color,
        isLoading: Bool = false,
        isDisabled: Bool = false,
        action: @escaping () -> Void
    ) {
        self.title = title
        self.icon = icon
        self.tint = tint
        self.isLoading = isLoading
        self.isDisabled = isDisabled
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if isLoading {
                    ProgressView()
                        .scaleEffect(0.55)
                        .frame(width: 14, height: 14)
                } else {
                    Image(systemName: icon)
                        .font(.system(size: 11, weight: .semibold))
                }
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
            }
            .padding(.horizontal, 13)
            .padding(.vertical, 6)
            .foregroundColor(Color.white)
            .background(
                RoundedRectangle(cornerRadius: 7)
                    .fill(tint.opacity(isDisabled ? 0.45 : (isHovered ? 0.88 : 1.0)))
            )
            .shadow(color: tint.opacity(isDisabled ? 0 : 0.22), radius: 3, x: 0, y: 1)
        }
        .buttonStyle(PlainButtonStyle())
        .disabled(isDisabled)
        .onHover { hovering in
            isHovered = hovering
        }
    }
}

// MARK: - 侧边栏单行导航项（遵循 macOS Finder / System Settings 选中质感）

public struct HIGSidebarRow: View {
    public let title: String
    public let icon: String
    public let iconColor: Color
    public let badgeCount: Int?
    public let isSelected: Bool
    public let action: () -> Void

    @State private var isHovered: Bool = false

    public init(
        title: String,
        icon: String,
        iconColor: Color,
        badgeCount: Int? = nil,
        isSelected: Bool,
        action: @escaping () -> Void
    ) {
        self.title = title
        self.icon = icon
        self.iconColor = iconColor
        self.badgeCount = badgeCount
        self.isSelected = isSelected
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: icon)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(isSelected ? Color.white : iconColor)
                    .frame(width: 18, alignment: .center)

                Text(title)
                    .font(.system(size: 13, weight: isSelected ? .medium : .regular))
                    .foregroundColor(isSelected ? Color.white : Color.primary)
                    .lineLimit(1)

                Spacer(minLength: 4)

                if let count = badgeCount, count > 0 {
                    Text("\(count)")
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundColor(isSelected ? Color.accentColor : Color.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(
                            Capsule()
                                .fill(isSelected ? Color.white.opacity(0.92) : Color(NSColor.quaternaryLabelColor).opacity(0.45))
                        )
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 7)
                    .fill(
                        isSelected
                            ? Color.accentColor
                            : (isHovered ? Color(NSColor.quaternaryLabelColor).opacity(0.35) : Color.clear)
                    )
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(PlainButtonStyle())
        .onHover { hovering in
            isHovered = hovering
        }
    }
}

// MARK: - 原生毛玻璃悬浮轻提示（HUD Toast）

public struct HIGToastHUD: View {
    public let message: String

    public init(message: String) {
        self.message = message
    }

    public var body: some View {
        HStack(spacing: 7) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(.accentColor)
            Text(message)
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(.primary)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(
            VisualEffectBackground(material: .hudWindow, blendingMode: .withinWindow)
                .clipShape(Capsule())
        )
        .overlay(
            Capsule()
                .stroke(HIGTheme.hairlineBorder, lineWidth: 0.75)
        )
        .shadow(color: Color.black.opacity(0.14), radius: 10, x: 0, y: 4)
    }
}
