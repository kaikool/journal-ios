import SwiftUI

/// Universal Apple HIG Sliding Segmented Bar & Tab List on the same glass as the buttons: the track is
/// one piece of glass and the selected segment is a capsule tinted with the brand colour, as on the
/// dock. Spring physics, matched geometry highlight and haptic feedback are kept.
public struct AppSegmentedBar<T: Hashable>: View {
    @Environment(\.appGlass) private var appGlass
    @Binding private var selection: T
    private let items: [T]
    private let titleFor: (T) -> String
    private let iconFor: ((T) -> String?)?
    private let badgeCountFor: ((T) -> Int?)?
    private let isScrollable: Bool
    private let height: CGFloat
    @Namespace private var segmentNamespace
    @Environment(\.colorScheme) private var colorScheme
    
    public init(
        selection: Binding<T>,
        items: [T],
        titleFor: @escaping (T) -> String,
        iconFor: ((T) -> String?)? = nil,
        badgeCountFor: ((T) -> Int?)? = nil,
        isScrollable: Bool = false,
        height: CGFloat = 36
    ) {
        self._selection = selection
        self.items = items
        self.titleFor = titleFor
        self.iconFor = iconFor
        self.badgeCountFor = badgeCountFor
        self.isScrollable = isScrollable
        self.height = height
    }
    
    private var trackShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: 11, style: .continuous)
    }
    
    public var body: some View {
        Group {
            if isScrollable {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        ForEach(items, id: \.self) { item in
                            segmentButton(for: item, isScrollable: true)
                        }
                    }
                    .padding(3)
                }
                .frame(height: height)
            } else {
                HStack(spacing: 2) {
                    ForEach(items, id: \.self) { item in
                        segmentButton(for: item, isScrollable: false)
                    }
                }
                .padding(3)
                .frame(height: height)
            }
        }
        .glassEffect(appGlass, in: trackShape)
    }
    
    @ViewBuilder
    private func segmentButton(for item: T, isScrollable: Bool) -> some View {
        let isSelected = selection == item
        Button {
            NativeHaptics.lightImpact()
            withAnimation(AppAnimations.springStandard) {
                selection = item
            }
        } label: {
            HStack(spacing: 4) {
                if let icon = iconFor?(item) {
                    Image(systemName: icon)
                        .font(isSelected ? AppTypography.actionButtonCompact : AppTypography.captionMedium)
                }
                Text(titleFor(item))
                    .font(isSelected ? AppTypography.actionButtonCompact : AppTypography.captionMedium)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                
                if let count = badgeCountFor?(item), count > 0 {
                    Text("\(count)")
                        .font(AppTypography.badgeMicro)
                        .monospacedDigit()
                        .lineLimit(1)
                        .padding(.horizontal, 4.5)
                        .padding(.vertical, 1)
                        .background(isSelected ? AppColors.brand : AppColors.secondaryBackground)
                        .foregroundColor(isSelected ? .white : AppColors.secondaryText)
                        .clipShape(Capsule())
                }
            }
            .foregroundColor(isSelected ? AppColors.brand : AppColors.secondaryText)
            .frame(maxWidth: isScrollable ? nil : .infinity, maxHeight: .infinity)
            .padding(.horizontal, isScrollable ? 12 : 0)
            .background {
                if isSelected {
                    Capsule()
                        .fill(AppColors.brand.opacity(colorScheme == .dark ? 0.32 : 0.18))
                        .matchedGeometryEffect(id: "ACTIVE_SEGMENT", in: segmentNamespace)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(ApplePressableButtonStyle())
    }
}

// MARK: - Standardized 2-choice tactile segmented toggle (Apple HIG)
/// Both choices are glass buttons: the selected one is prominent glass tinted with its colour and the
/// other is plain glass.
public struct AppBinarySegmentedToggle<T: Equatable>: View {
    @Environment(\.appGlass) private var appGlass
    @Binding private var selection: T
    private let firstOption: T
    private let firstTitle: String
    private let firstIcon: String
    private let firstActiveColor: Color
    
    private let secondOption: T
    private let secondTitle: String
    private let secondIcon: String
    private let secondActiveColor: Color
    
    public init(
        selection: Binding<T>,
        firstOption: T,
        firstTitle: String,
        firstIcon: String,
        firstActiveColor: Color = AppColors.profit,
        secondOption: T,
        secondTitle: String,
        secondIcon: String,
        secondActiveColor: Color = AppColors.loss
    ) {
        self._selection = selection
        self.firstOption = firstOption
        self.firstTitle = firstTitle
        self.firstIcon = firstIcon
        self.firstActiveColor = firstActiveColor
        self.secondOption = secondOption
        self.secondTitle = secondTitle
        self.secondIcon = secondIcon
        self.secondActiveColor = secondActiveColor
    }
    
    private func option(_ value: T, title: String, icon: String, tint: Color) -> some View {
        let isSelected = selection == value
        let label = HStack(spacing: 6) {
            Image(systemName: icon)
                .font(AppTypography.actionButton)
            Text(title)
                .font(AppTypography.actionButton)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 40)
        .foregroundColor(isSelected ? .white : AppColors.secondaryText)
        
        return Group {
            if isSelected {
                label.glassEffect(appGlass.tint(tint).interactive(), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            } else {
                label.glassEffect(appGlass.interactive(), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
        }
    }
    
    public var body: some View {
        HStack(spacing: 8) {
            Button {
                NativeHaptics.selection()
                selection = firstOption
            } label: {
                option(firstOption, title: firstTitle, icon: firstIcon, tint: firstActiveColor)
            }
            .buttonStyle(ApplePressableButtonStyle())
            
            Button {
                NativeHaptics.selection()
                selection = secondOption
            } label: {
                option(secondOption, title: secondTitle, icon: secondIcon, tint: secondActiveColor)
            }
            .buttonStyle(ApplePressableButtonStyle())
        }
    }
}
