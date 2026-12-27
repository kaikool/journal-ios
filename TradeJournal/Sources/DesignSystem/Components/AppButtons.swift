import SwiftUI

public struct ApplePressableButtonStyle: ButtonStyle {
    public init() {}
    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.96 : 1.0)
            .opacity(configuration.isPressed ? 0.92 : 1.0)
            .animation(AppAnimations.springQuick, value: configuration.isPressed)
    }
}

// Every button in the app draws the same chrome: the system's Liquid Glass. The one main action of a
// context is prominent glass tinted with the brand colour; every other button is plain glass whose
// label carries the tint. No component here paints its own fill, capsule, stroke or shadow, so a
// button looks the same in a sheet toolbar, a card and a form.
fileprivate let glassTint = AppColors.primaryText

/// Standardized Apple HIG Trading Terminal button with spring physics and haptics
public struct AppButton: View {
    @Environment(\.appGlass) private var appGlass
    public enum Style {
        case primary, secondary, outline, destructive
    }
    public enum Size {
        case regular, compact
    }
    
    private let title: String
    private let iconName: String?
    private let style: Style
    private let size: Size
    private let fullWidth: Bool
    private let isLoading: Bool
    private let action: () -> Void
    
    public init(
        _ title: String,
        icon: String? = nil,
        style: Style = .primary,
        size: Size = .regular,
        fullWidth: Bool = false,
        isLoading: Bool = false,
        action: @escaping () -> Void
    ) {
        self.title = title
        self.iconName = icon
        self.style = style
        self.size = size
        self.fullWidth = fullWidth
        self.isLoading = isLoading
        self.action = action
    }
    
    private var label: some View {
        HStack(spacing: size == .compact ? 4 : 6) {
            if isLoading {
                ProgressView()
                    .progressViewStyle(CircularProgressViewStyle(tint: AppColors.brand))
            } else if let icon = iconName {
                Image(systemName: icon)
                    .font(size == .compact ? AppTypography.actionButtonCompact : AppTypography.actionButton)
            }
            Text(title)
                .font(size == .compact ? AppTypography.actionButtonCompact : AppTypography.actionButton)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
    }
    
    public var body: some View {
        let button = Button {
            if style == .primary {
                NativeHaptics.mediumImpact()
            } else {
                NativeHaptics.lightImpact()
            }
            action()
        } label: {
            label
        }
        
        return Group {
            switch style {
            case .primary:
                button.buttonStyle(.glassProminent).tint(AppColors.brand)
            case .destructive:
                button.buttonStyle(.glass(appGlass)).tint(AppColors.loss)
            case .secondary, .outline:
                button.buttonStyle(.glass(appGlass)).tint(glassTint)
            }
        }
        .frame(maxWidth: fullWidth ? .infinity : nil)
        .disabled(isLoading)
    }
}

// MARK: - Specialized Single Source of Truth Buttons

public struct AppPrimaryButton: View {
    let title: String
    let icon: String?
    let isEnabled: Bool
    let fullWidth: Bool
    let height: CGFloat
    let action: () -> Void
    
    public init(
        _ title: String,
        icon: String? = nil,
        isEnabled: Bool = true,
        fullWidth: Bool = false,
        height: CGFloat = 38,
        action: @escaping () -> Void
    ) {
        self.title = title
        self.icon = icon
        self.isEnabled = isEnabled
        self.fullWidth = fullWidth
        self.height = height
        self.action = action
    }
    
    public var body: some View {
        Button {
            NativeHaptics.mediumImpact()
            action()
        } label: {
            HStack(spacing: 5) {
                if let icon = icon {
                    Image(systemName: icon)
                        .font(height <= 32 ? AppTypography.actionButtonCompact : AppTypography.actionButton)
                }
                Text(title)
                    .font(height <= 32 ? AppTypography.actionButtonCompact : AppTypography.actionButton)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
        }
        .buttonStyle(.glassProminent)
        .tint(isEnabled ? AppColors.brand : AppColors.secondaryBackground)
        .frame(maxWidth: fullWidth ? .infinity : nil)
        .disabled(!isEnabled)
    }
}

public struct AppSecondaryButton: View {
    @Environment(\.appGlass) private var appGlass
    let title: String
    let icon: String?
    let isEnabled: Bool
    let fullWidth: Bool
    let height: CGFloat
    let action: () -> Void
    
    public init(
        _ title: String,
        icon: String? = nil,
        isEnabled: Bool = true,
        fullWidth: Bool = false,
        height: CGFloat = 38,
        action: @escaping () -> Void
    ) {
        self.title = title
        self.icon = icon
        self.isEnabled = isEnabled
        self.fullWidth = fullWidth
        self.height = height
        self.action = action
    }
    
    public var body: some View {
        Button {
            NativeHaptics.lightImpact()
            action()
        } label: {
            HStack(spacing: 5) {
                if let icon = icon {
                    Image(systemName: icon)
                        .font(height <= 32 ? AppTypography.actionButtonCompact : AppTypography.actionButton)
                }
                Text(title)
                    .font(height <= 32 ? AppTypography.actionButtonCompact : AppTypography.actionButton)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
        }
        .buttonStyle(.glass(appGlass))
        .tint(isEnabled ? glassTint : AppColors.secondaryText)
        .frame(maxWidth: fullWidth ? .infinity : nil)
        .disabled(!isEnabled)
    }
}

public struct AppDestructiveButton: View {
    @Environment(\.appGlass) private var appGlass
    let title: String
    let icon: String?
    let fullWidth: Bool
    let height: CGFloat
    let action: () -> Void
    
    public init(
        _ title: String,
        icon: String? = "trash",
        fullWidth: Bool = false,
        height: CGFloat = 38,
        action: @escaping () -> Void
    ) {
        self.title = title
        self.icon = icon
        self.fullWidth = fullWidth
        self.height = height
        self.action = action
    }
    
    public var body: some View {
        Button {
            NativeHaptics.lightImpact()
            action()
        } label: {
            HStack(spacing: 6) {
                if let icon = icon {
                    Image(systemName: icon)
                        .font(height <= 32 ? AppTypography.actionButtonCompact : AppTypography.actionButton)
                }
                Text(title)
                    .font(height <= 32 ? AppTypography.actionButtonCompact : AppTypography.actionButton)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
        }
        .buttonStyle(.glass(appGlass))
        .tint(AppColors.loss)
        .frame(maxWidth: fullWidth ? .infinity : nil)
    }
}

public struct AppIconPodButton: View {
    @Environment(\.appGlass) private var appGlass
    let icon: String
    let color: Color
    let size: CGFloat
    let label: String
    let action: () -> Void
    
    public init(
        icon: String,
        color: Color = AppColors.secondaryText,
        size: CGFloat = 32,
        label: String = "",
        action: @escaping () -> Void
    ) {
        self.icon = icon
        self.color = color
        self.size = size
        self.label = label
        self.action = action
    }
    
    public var body: some View {
        Button {
            NativeHaptics.lightImpact()
            action()
        } label: {
            Image(systemName: icon)
                .font(size <= 32 ? AppTypography.actionButtonCompact : AppTypography.actionButton)
        }
        .buttonStyle(.glass(appGlass))
        .tint(color)
        .accessibilityLabel(label.isEmpty ? icon : label)
    }
}

/// Standardized Apple HIG Action Pill for navigation and filter bars (e.g. Add Trade, View my day, Ask AI).
public struct AppActionPill: View {
    @Environment(\.appGlass) private var appGlass
    private let title: String
    private let icon: String?
    private let isPrimary: Bool
    private let action: () -> Void
    
    public init(
        _ title: String,
        icon: String? = nil,
        isPrimary: Bool = false,
        action: @escaping () -> Void
    ) {
        self.title = title
        self.icon = icon
        self.isPrimary = isPrimary
        self.action = action
    }
    
    public var body: some View {
        let button = Button {
            if isPrimary {
                NativeHaptics.mediumImpact()
            } else {
                NativeHaptics.lightImpact()
            }
            action()
        } label: {
            HStack(spacing: 5) {
                if let icon = icon {
                    Image(systemName: icon)
                        .font(AppTypography.actionPill)
                }
                Text(title)
                    .font(AppTypography.actionPill)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
        }
        
        return Group {
            if isPrimary {
                button.buttonStyle(.glassProminent).tint(AppColors.brand)
            } else {
                button.buttonStyle(.glass(appGlass)).tint(glassTint)
            }
        }
        .fixedSize()
    }
}

/// Standardized Apple HIG Back Button for sub-pages and pushed navigation.
public struct AppBackButton: View {
    @Environment(\.appGlass) private var appGlass
    private let title: String?
    private let action: () -> Void
    
    public init(_ title: String? = nil, action: @escaping () -> Void) {
        self.title = title
        self.action = action
    }
    
    public var body: some View {
        Button {
            NativeHaptics.mediumImpact()
            action()
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "chevron.left")
                    .font(AppTypography.actionPill)
                if let title = title, !title.isEmpty {
                    Text(title)
                        .font(AppTypography.actionPill)
                }
            }
        }
        .buttonStyle(.glass(appGlass))
        .tint(glassTint)
        .frame(minWidth: 44, minHeight: 44)
        .zIndex(999)
    }
}

/// Standardized Apple HIG Action Pill Navigation Link (e.g. View my day).
public struct AppActionPillLink<Destination: View>: View {
    @Environment(\.appGlass) private var appGlass
    private let title: String
    private let icon: String?
    private let isPrimary: Bool
    private let destination: Destination
    
    public init(
        _ title: String,
        icon: String? = nil,
        isPrimary: Bool = false,
        destination: Destination
    ) {
        self.title = title
        self.icon = icon
        self.isPrimary = isPrimary
        self.destination = destination
    }
    
    public var body: some View {
        let link = NavigationLink(destination: destination) {
            HStack(spacing: 5) {
                if let icon = icon {
                    Image(systemName: icon)
                        .font(AppTypography.actionPill)
                }
                Text(title)
                    .font(AppTypography.actionPill)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
        }
        
        return Group {
            if isPrimary {
                link.buttonStyle(.glassProminent).tint(AppColors.brand)
            } else {
                link.buttonStyle(.glass(appGlass)).tint(glassTint)
            }
        }
        .fixedSize()
    }
}

/// Standardized Apple HIG Action Menu Pill for top action slot with a dropdown menu (e.g. Prop Firm "New").
/// A menu has no system glass style, so its label carries the glass itself.
public struct AppActionMenu<MenuContent: View>: View {
    @Environment(\.appGlass) private var appGlass
    private let title: String
    private let icon: String?
    private let isPrimary: Bool
    private let menuContent: MenuContent
    
    public init(
        _ title: String,
        icon: String? = nil,
        isPrimary: Bool = true,
        @ViewBuilder menuContent: () -> MenuContent
    ) {
        self.title = title
        self.icon = icon
        self.isPrimary = isPrimary
        self.menuContent = menuContent()
    }
    
    public var body: some View {
        let menu = Menu {
            menuContent
        } label: {
            HStack(spacing: 4) {
                if let icon = icon {
                    Image(systemName: icon)
                        .font(AppTypography.actionPill)
                }
                Text(title)
                    .font(AppTypography.actionPill)
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(AppTypography.captionMicro)
            }
            .foregroundColor(isPrimary ? AppColors.brandTextOnDark : AppColors.primaryText)
            .padding(.horizontal, 12)
            .frame(height: 34)
        }
        
        return Group {
            if isPrimary {
                menu.glassEffect(appGlass.tint(AppColors.brand).interactive(), in: .capsule)
            } else {
                menu.glassEffect(appGlass.interactive(), in: .capsule)
            }
        }
        .fixedSize()
    }
}

/// Standardized Apple HIG Hyperlink Action Button (e.g. "Full calendar >", "View all >").
/// A text link carries no chrome.
public struct AppLinkButton: View {
    private let title: String
    private let icon: String?
    private let action: () -> Void
    
    public init(_ title: String, icon: String? = "chevron.right", action: @escaping () -> Void) {
        self.title = title
        self.icon = icon
        self.action = action
    }
    
    public var body: some View {
        Button {
            NativeHaptics.lightImpact()
            action()
        } label: {
            HStack(spacing: 3) {
                Text(title)
                    .font(AppTypography.captionBold)
                    .lineLimit(1)
                if let icon = icon {
                    Image(systemName: icon)
                        .font(AppTypography.badgeMicro)
                }
            }
            .foregroundColor(AppColors.brand)
            .contentShape(Rectangle())
        }
        .buttonStyle(ApplePressableButtonStyle())
    }
}
