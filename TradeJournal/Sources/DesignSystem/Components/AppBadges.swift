import SwiftUI

/// Win / Loss ratio bar visualization matching web journal-progress-visual
public struct AppRatioBar: View {
    private let greenRatio: Double
    @State private var animatedRatio: Double = 0.5
    
    public init(greenRatio: Double) {
        self.greenRatio = min(max(greenRatio, 0.05), 0.95)
    }
    
    public var body: some View {
        GeometryReader { proxy in
            HStack(spacing: 2) {
                Capsule()
                    .fill(AppColors.profit)
                    .frame(width: max(6, proxy.size.width * CGFloat(animatedRatio) - 1))
                
                Capsule()
                    .fill(AppColors.loss)
                    .frame(maxWidth: .infinity)
            }
        }
        .frame(height: 6)
        .onAppear {
            withAnimation(AppAnimations.sheetSpring) {
                animatedRatio = greenRatio
            }
        }
        .onChange(of: greenRatio) { _, newRatio in
            withAnimation(AppAnimations.sheetSpring) {
                animatedRatio = newRatio
            }
        }
    }
}

/// Status badge: a small capsule tinted with the status colour, whose label carries that colour.
/// colour, whose label carries that colour.
/// - profit, loss, brand, warning, custom: glass tinted with that colour
/// - secondary, neutral: plain glass
/// - outline: plain glass with secondary text
public struct AppBadge: View {
    public enum Variant {
        case profit
        case loss
        case brand
        case warning
        case secondary
        case neutral
        case outline
        case custom(color: Color)
    }
    
    private let text: String
    private let icon: String?
    private let variant: Variant
    
    public init(_ text: String, icon: String? = nil, variant: Variant = .secondary) {
        self.text = text
        self.icon = icon
        self.variant = variant
    }
    
    public init(_ text: String, icon: String? = nil, style: Variant) {
        self.text = text
        self.icon = icon
        self.variant = style
    }
    
    public init(_ text: String, icon: String? = nil, color: Color) {
        self.text = text
        self.icon = icon
        if color == AppColors.profit {
            self.variant = .profit
        } else if color == AppColors.loss {
            self.variant = .loss
        } else if color == AppColors.brand {
            self.variant = .brand
        } else if color == AppColors.warning {
            self.variant = .warning
        } else {
            self.variant = .custom(color: color)
        }
    }
    
    public init(text: String, icon: String? = nil, color: Color) {
        self.init(text, icon: icon, color: color)
    }
    
    public var body: some View {
        let content = HStack(spacing: 3.5) {
            if let icon = icon {
                Image(systemName: icon)
                    .font(AppTypography.badgeMicro)
            }
            Text(text)
                .font(AppTypography.badgeStandard)
                .lineLimit(1)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .foregroundColor(foregroundColor)
        
        // Content layer: a tinted capsule, no glass. Glass is kept for controls; in a scrolling list
        // every glass badge would add a blur pass for every row.
        return content
            .background(isOutline ? Color.clear : (tintColor?.opacity(0.14) ?? AppColors.secondaryBackground))
            .clipShape(Capsule())
    }
    
    private var isOutline: Bool {
        if case .outline = variant { return true }
        return false
    }
    
    private var tintColor: Color? {
        switch variant {
        case .profit: return AppColors.profit
        case .loss: return AppColors.loss
        case .brand: return AppColors.brand
        case .warning: return AppColors.warning
        case .secondary, .neutral, .outline: return nil
        case .custom(let color): return color
        }
    }
    
    private var foregroundColor: Color {
        switch variant {
        case .profit: return AppColors.profit
        case .loss: return AppColors.loss
        case .brand: return AppColors.brand
        case .warning: return AppColors.warning
        case .secondary, .neutral: return AppColors.primaryText
        case .outline: return AppColors.secondaryText
        case .custom(let color): return color
        }
    }
}

/// Standardized menu picker chip: interactive glass with the selection and a chevron.
public struct AppleMenuChip<Content: View>: View {
    @Environment(\.appGlass) private var appGlass
    private let title: String
    private let selectionText: String
    private let icon: String?
    private let menuContent: Content
    
    public init(
        title: String? = nil,
        selectionText: String,
        icon: String? = nil,
        @ViewBuilder menuContent: () -> Content
    ) {
        self.title = title ?? ""
        self.selectionText = selectionText
        self.icon = icon
        self.menuContent = menuContent()
    }
    
    public var body: some View {
        Menu {
            menuContent
        } label: {
            HStack(spacing: 5) {
                if let icon = icon {
                    Image(systemName: icon)
                        .font(AppTypography.actionButtonCompact)
                        .foregroundColor(AppColors.secondaryText)
                }
                if !title.isEmpty {
                    Text("\(title):")
                        .font(AppTypography.captionMicro)
                        .foregroundColor(AppColors.secondaryText)
                }
                Text(selectionText)
                    .font(AppTypography.menuChip)
                    .foregroundColor(AppColors.primaryText)
                    .lineLimit(1)
                    .truncationMode(.tail)
                
                Image(systemName: "chevron.up.chevron.down")
                    .font(AppTypography.captionMicro)
                    .foregroundColor(AppColors.secondaryText.opacity(0.8))
            }
            .padding(.horizontal, 10)
            .frame(height: 34)
        }
        .glassEffect(appGlass.interactive(), in: Capsule())
        .buttonStyle(ApplePressableButtonStyle())
    }
}
