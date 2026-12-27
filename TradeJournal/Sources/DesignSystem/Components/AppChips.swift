import SwiftUI

/// Unified filter chip on the same glass as the buttons. A selected chip is prominent glass tinted
/// with the active colour and a white label; an unselected one is plain glass with a secondary label.
public struct AppFilterChip: View {
    public let title: String
    public let isSelected: Bool
    public let icon: String?
    public let count: Int?
    public let height: CGFloat
    public let activeColor: Color
    public let action: () -> Void
    
    public init(
        _ title: String,
        isSelected: Bool,
        icon: String? = nil,
        count: Int? = nil,
        height: CGFloat = 30,
        activeColor: Color = AppColors.brand,
        action: @escaping () -> Void
    ) {
        self.title = title
        self.isSelected = isSelected
        self.icon = icon
        self.count = count
        self.height = height
        self.activeColor = activeColor
        self.action = action
    }
    
    private var label: some View {
        HStack(spacing: 4.5) {
            if let icon = icon {
                Image(systemName: icon)
                    .font(isSelected ? AppTypography.captionBold : AppTypography.captionMicro)
            }
            
            Text(title)
                .font(isSelected ? AppTypography.captionBold : AppTypography.captionMicro)
                .lineLimit(1)
            
            if let count = count {
                Text("\(count)")
                    .font(AppTypography.badgeMicro)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1.5)
                    .background(isSelected ? Color.white.opacity(0.28) : AppColors.secondaryBackground)
                    .foregroundColor(isSelected ? .white : AppColors.secondaryText)
                    .clipShape(Capsule())
            }
        }
        .padding(.horizontal, 11)
        .frame(height: height)
    }
    
    public var body: some View {
        Button {
            NativeHaptics.lightImpact()
            action()
        } label: {
            label
                .foregroundColor(isSelected ? .white : AppColors.secondaryText)
                .modifier(GlassChip(isSelected: isSelected, tint: activeColor))
        }
        .buttonStyle(ApplePressableButtonStyle())
    }
}

/// Applies the chip's glass: prominent tinted glass when selected, plain interactive glass otherwise.
private struct GlassChip: ViewModifier {
    @Environment(\.appGlass) private var appGlass
    let isSelected: Bool
    let tint: Color
    
    func body(content: Content) -> some View {
        if isSelected {
            content.glassEffect(appGlass.tint(tint).interactive(), in: Capsule())
        } else {
            content.glassEffect(appGlass.interactive(), in: Capsule())
        }
    }
}

/// Unified trade tag on the same glass as the badges, tinted with its colour, with an optional remove action.
public struct AppTag: View {
    public let title: String
    public let color: Color
    public let prefix: String?
    public let onRemove: (() -> Void)?
    
    public init(
        _ title: String,
        color: Color = AppColors.brand,
        prefix: String? = "#",
        onRemove: (() -> Void)? = nil
    ) {
        self.title = title
        self.color = color
        self.prefix = prefix
        self.onRemove = onRemove
    }
    
    public var body: some View {
        HStack(spacing: 4) {
            Text("\(prefix ?? "")\(title)")
                .font(AppTypography.badgeStandard)
                .foregroundColor(color)
                .lineLimit(1)
            
            if let onRemove = onRemove {
                Button {
                    NativeHaptics.lightImpact()
                    onRemove()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(AppTypography.captionMicro)
                        .foregroundColor(color.opacity(0.75))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Remove \(title)")
            }
        }
        .padding(.horizontal, onRemove != nil ? 8 : 10)
        .padding(.vertical, 4)
        .background(color.opacity(0.12))
        .clipShape(Capsule())
    }
}
