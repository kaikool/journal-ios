import SwiftUI

/// Standardized Modal Action Buttons adhering 1:1 to the Shell Header design system.
/// Every modal in the application uses these buttons for one visual hierarchy:
/// - The same system Liquid Glass as every other button in the app: prominent glass tinted with the
///   brand colour for the main action (`Done`, `Save`, `Create`), plain glass for icon actions
/// - Identical typography (`AppTypography.actionButtonCompact`)
/// - At least the Apple HIG 44pt touch target, provided by the system button sizing
/// - Tactile ApplePressableButtonStyle with native spring feedback
public typealias ModalCloseButton = ModalDismissButton
public typealias ModalCircleButton = ModalIconButton

extension ToolbarContent {
    /// The sheet buttons carry their own glass. iOS 26 would otherwise put each toolbar item in a second
    /// shared glass capsule, which is what made the old buttons look wrapped in glass.
    func withoutSharedGlass() -> some ToolbarContent {
        sharedBackgroundVisibility(.hidden)
    }
}

// MARK: - Circular Dismiss Button (xmark)
public struct ModalDismissButton: View {
    @Environment(\.appGlass) private var appGlass
    let action: () -> Void
    
    public init(action: @escaping () -> Void) {
        self.action = action
    }
    
    public var body: some View {
        Button {
            NativeHaptics.lightImpact()
            action()
        } label: {
            Image(systemName: "xmark")
                .font(AppTypography.actionButtonCompact)
        }
        .buttonStyle(.glass(appGlass))
        .tint(AppColors.secondaryText)
        .accessibilityLabel("Close")
    }
}

// MARK: - Circular Back Button (chevron.left)
public struct ModalBackButton: View {
    @Environment(\.appGlass) private var appGlass
    let action: () -> Void
    
    public init(action: @escaping () -> Void) {
        self.action = action
    }
    
    public var body: some View {
        Button {
            NativeHaptics.lightImpact()
            action()
        } label: {
            Image(systemName: "chevron.left")
                .font(AppTypography.actionButtonCompact)
        }
        .buttonStyle(.glass(appGlass))
        .tint(AppColors.primaryText)
        .accessibilityLabel("Back")
    }
}

// MARK: - Destructive Action / Delete Button (trash or pill)
public struct ModalDeleteButton: View {
    @Environment(\.appGlass) private var appGlass
    let title: String?
    let action: () -> Void
    
    public init(_ title: String? = nil, action: @escaping () -> Void) {
        self.title = title
        self.action = action
    }
    
    public init(title: String, action: @escaping () -> Void) {
        self.title = title
        self.action = action
    }
    
    public var body: some View {
        Button {
            NativeHaptics.lightImpact()
            action()
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "trash")
                    .font(AppTypography.actionButtonCompact)
                if let title = title {
                    Text(title)
                        .font(AppTypography.actionButtonCompact)
                }
            }
        }
        .buttonStyle(.glass(appGlass))
        .tint(AppColors.loss)
        .accessibilityLabel(title ?? "Delete")
    }
}

// MARK: - Primary Action Button (e.g. Done, Save, Create)
public struct ModalPrimaryButton: View {
    let title: String
    let icon: String?
    let isEnabled: Bool
    let action: () -> Void
    
    public init(_ title: String, icon: String? = nil, isEnabled: Bool = true, action: @escaping () -> Void) {
        self.title = title
        self.icon = icon
        self.isEnabled = isEnabled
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
                        .font(AppTypography.actionButtonCompact)
                }
                Text(title)
                    .font(AppTypography.actionButtonCompact)
            }
        }
        .buttonStyle(.glassProminent)
        .tint(isEnabled ? AppColors.brand : AppColors.secondaryBackground)
        .disabled(!isEnabled)
    }
}

// MARK: - Secondary Cancel Button
public struct ModalSecondaryButton: View {
    @Environment(\.appGlass) private var appGlass
    let title: String
    let action: () -> Void
    
    public init(_ title: String = "Cancel", action: @escaping () -> Void) {
        self.title = title
        self.action = action
    }
    
    public var body: some View {
        Button {
            NativeHaptics.lightImpact()
            action()
        } label: {
            Text(title)
                .font(AppTypography.actionButtonCompact)
        }
        .buttonStyle(.glass(appGlass))
        .tint(AppColors.primaryText)
    }
}

// MARK: - Circular Icon Action Button (e.g. AI Coach, Edit, Settings)
public struct ModalIconButton: View {
    @Environment(\.appGlass) private var appGlass
    let icon: String
    let color: Color
    let label: String
    let action: () -> Void
    
    public init(icon: String, color: Color = AppColors.secondaryText, label: String = "", action: @escaping () -> Void) {
        self.icon = icon
        self.color = color
        self.label = label
        self.action = action
    }
    
    public var body: some View {
        Button {
            NativeHaptics.lightImpact()
            action()
        } label: {
            Image(systemName: icon)
                .font(AppTypography.actionButtonCompact)
        }
        .buttonStyle(.glass(appGlass))
        .tint(color)
        .accessibilityLabel(label.isEmpty ? icon : label)
    }
}
