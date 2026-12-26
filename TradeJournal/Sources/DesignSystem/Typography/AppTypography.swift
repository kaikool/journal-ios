import SwiftUI

/// Unified Typography System for TradeJournal iOS
/// Conforms strictly to the 9-Tier Semantic Scale:
/// - Tier 1: Hero Financial Display (26-28pt bold, monospaced digits)
/// - Tier 2: Major Metric Display (20-22pt bold, monospaced digits)
/// - Tier 3: Page & Sheet Titles (17pt bold rounded)
/// - Tier 4: Section & Card Headers (13.5-14pt bold)
/// - Tier 5: Primary Row Title & Form Inputs (14-14.5pt semibold/medium)
/// - Tier 6: Secondary Subtitles & Form Labels (12-12.5pt medium/regular)
/// - Tier 7: Key-Value Metric Pairs (Label 11.5pt medium, Value 13pt bold mono)
/// - Tier 8: Badges, Pills & Action Buttons (Action 12-13.5pt, Badge 10pt bold, Micro 9pt)
/// - Tier 9: Micro Metadata & Footers (10-10.5pt regular/medium)
public enum AppTypography {
    
    // MARK: - Tier 1: Hero Financial Display (Net P&L, Total Balance)
    public static let displayHero = AppTypography.scaledFont(size: 26, weight: .bold, design: .default).monospacedDigit()
    public static let displayHeroLarge = AppTypography.scaledFont(size: 28, weight: .bold, design: .default).monospacedDigit()
    public static let metricHero = AppTypography.scaledFont(size: 28, weight: .bold, design: .default).monospacedDigit()
    public static let numberHero = AppTypography.scaledFont(size: 28, weight: .bold, design: .default).monospacedDigit()
    
    // MARK: - Tier 2: Major Financial Metrics (KPI Cards, Equity, Drawdown)
    public static let displayMajor = AppTypography.scaledFont(size: 21, weight: .bold, design: .default).monospacedDigit()
    public static let displayMedium = AppTypography.scaledFont(size: 18, weight: .bold, design: .default).monospacedDigit()
    public static let metricLarge = AppTypography.scaledFont(size: 22, weight: .bold, design: .default).monospacedDigit()
    public static let metricMedium = AppTypography.scaledFont(size: 18, weight: .bold, design: .default).monospacedDigit()
    public static let metricCompact = AppTypography.scaledFont(size: 15, weight: .bold, design: .default).monospacedDigit()
    public static let numberLarge = AppTypography.scaledFont(size: 20, weight: .bold, design: .default).monospacedDigit()
    public static let numberMedium = AppTypography.scaledFont(size: 15, weight: .semibold, design: .default).monospacedDigit()
    
    // MARK: - Tier 3: Page & Modal Navigation Titles
    public static let pageTitle = AppTypography.scaledFont(size: 17, weight: .bold, design: .rounded)
    public static let pageHeroTitle = AppTypography.scaledFont(size: 17, weight: .bold, design: .rounded)
    public static let sheetTitle = AppTypography.scaledFont(size: 17, weight: .bold, design: .rounded)
    
    // MARK: - Tier 4: Section & Card Headers
    public static let sectionHeader = AppTypography.scaledFont(size: 14, weight: .bold, design: .default)
    public static let cardHeader = AppTypography.scaledFont(size: 14, weight: .bold, design: .default)
    public static let cardHeaderLarge = AppTypography.scaledFont(size: 14.5, weight: .bold, design: .default)
    public static let cardTitle = AppTypography.scaledFont(size: 14, weight: .bold, design: .default)
    public static let cardHeaderUppercase = AppTypography.scaledFont(size: 11.5, weight: .semibold, design: .default)
    
    // MARK: - Tier 5: Primary Row Titles & Form Inputs
    public static let rowPrimary = AppTypography.scaledFont(size: 14.5, weight: .bold, design: .default)
    public static let rowTitle = AppTypography.scaledFont(size: 14, weight: .semibold, design: .default)
    public static let formInput = AppTypography.scaledFont(size: 14, weight: .medium, design: .default)
    public static let formInputMono = AppTypography.scaledFont(size: 14, weight: .semibold, design: .default).monospacedDigit()
    public static let inputText = AppTypography.scaledFont(size: 14, weight: .medium, design: .default)
    public static let inputTextMedium = AppTypography.scaledFont(size: 14, weight: .medium, design: .default)
    public static let inputTextBold = AppTypography.scaledFont(size: 14, weight: .semibold, design: .default)
    public static let body = AppTypography.scaledFont(size: 13.5, weight: .regular, design: .default)
    public static let bodyMedium = AppTypography.scaledFont(size: 13.5, weight: .medium, design: .default)
    public static let bodyBold = AppTypography.scaledFont(size: 13.5, weight: .semibold, design: .default)
    
    // MARK: - Tier 6: Secondary Subtitles & Form Labels
    public static let rowSecondary = AppTypography.scaledFont(size: 12.5, weight: .regular, design: .default)
    public static let rowSubtitle = AppTypography.scaledFont(size: 12.5, weight: .regular, design: .default)
    public static let formLabel = AppTypography.scaledFont(size: 12.5, weight: .medium, design: .default)
    public static let subheadline = AppTypography.scaledFont(size: 13, weight: .regular, design: .default)
    public static let subheading = AppTypography.scaledFont(size: 13, weight: .regular, design: .default)
    public static let subheadlineBold = AppTypography.scaledFont(size: 13, weight: .semibold, design: .default)
    public static let subheadingBold = AppTypography.scaledFont(size: 13, weight: .semibold, design: .default)
    
    // MARK: - Tier 7: Key-Value Metric Pairs
    public static let statLabel = AppTypography.scaledFont(size: 11.5, weight: .medium, design: .default)
    public static let statValue = AppTypography.scaledFont(size: 13, weight: .bold, design: .default).monospacedDigit()
    public static let statValueMedium = AppTypography.scaledFont(size: 13, weight: .semibold, design: .default).monospacedDigit()
    public static let numberSmall = AppTypography.scaledFont(size: 13, weight: .semibold, design: .default).monospacedDigit()
    public static let numberCaption = AppTypography.scaledFont(size: 11.5, weight: .medium, design: .default).monospacedDigit()
    
    // MARK: - Tier 8: Badges, Pills & Action Buttons
    public static let actionButton = AppTypography.scaledFont(size: 13.5, weight: .semibold, design: .rounded)
    public static let actionButtonCompact = AppTypography.scaledFont(size: 12, weight: .semibold, design: .rounded)
    public static let actionPill = AppTypography.scaledFont(size: 12, weight: .semibold, design: .rounded)
    public static let filterChip = AppTypography.scaledFont(size: 12, weight: .semibold, design: .rounded)
    public static let menuChip = AppTypography.scaledFont(size: 12, weight: .semibold, design: .rounded)
    public static let pill = AppTypography.scaledFont(size: 11, weight: .medium, design: .default)
    public static let badge = AppTypography.scaledFont(size: 10, weight: .bold, design: .default)
    public static let badgeStandard = AppTypography.scaledFont(size: 10, weight: .bold, design: .default)
    public static let badgeMicro = AppTypography.scaledFont(size: 9, weight: .bold, design: .default)
    public static let badgeTiny = AppTypography.scaledFont(size: 9, weight: .bold, design: .default)
    public static let badgeMarker = AppTypography.scaledFont(size: 7.5, weight: .bold, design: .default)
    public static let badgeMarkerSmall = AppTypography.scaledFont(size: 6.5, weight: .black, design: .default)
    
    // MARK: - Tier 9: Micro Metadata & Footers
    public static let caption = AppTypography.scaledFont(size: 11.5, weight: .regular, design: .default)
    public static let captionMedium = AppTypography.scaledFont(size: 11.5, weight: .medium, design: .default)
    public static let captionBold = AppTypography.scaledFont(size: 11.5, weight: .bold, design: .default)
    public static let monoCaption = AppTypography.scaledFont(size: 11.5, weight: .regular, design: .default).monospacedDigit()
    public static let captionMicro = AppTypography.scaledFont(size: 10, weight: .medium, design: .default)
    public static let microCaption = AppTypography.scaledFont(size: 10, weight: .medium, design: .default)
    public static let numberMicro = AppTypography.scaledFont(size: 10, weight: .medium, design: .default).monospacedDigit()
    public static let footnote = AppTypography.scaledFont(size: 11, weight: .regular, design: .default)
    public static let disclaimer = AppTypography.scaledFont(size: 10, weight: .regular, design: .default)
    public static let codeBlock = AppTypography.scaledFont(size: 11.5, weight: .regular, design: .monospaced)
    
    // MARK: - Helper Functions
    /// `Font.system(size:)` ignores the user's text-size setting. Scaling the point size through
    /// `UIFontMetrics` keeps the designed hierarchy unchanged at the default text size (the scaled
    /// value equals the input there) and grows or shrinks every token with Dynamic Type. The tokens
    /// are built once per launch, so a text-size change made while the app runs applies at its next launch.
    public static func scaledFont(size: CGFloat, weight: Font.Weight = .regular, design: Font.Design = .default) -> Font {
        let scaledSize = UIFontMetrics(forTextStyle: .body).scaledValue(for: size)
        return Font.system(size: scaledSize, weight: weight, design: design)
    }
    
    public static func number(_ size: CGFloat, weight: Font.Weight = .semibold) -> Font {
        AppTypography.scaledFont(size: size, weight: weight, design: .default).monospacedDigit()
    }
    
    public static func financialNumber(size: CGFloat = 24, weight: Font.Weight = .bold) -> Font {
        AppTypography.scaledFont(size: size, weight: weight, design: .default).monospacedDigit()
    }
    
    // Standard HIG Headings
    public static let largeTitle = Font.largeTitle.weight(.bold)
    public static let title = Font.title.weight(.bold)
    public static let title2 = Font.title2.weight(.bold)
    public static let title3 = Font.title3.weight(.semibold)
    public static let headline = Font.headline.weight(.bold)
    
    // MARK: - Specialized Brand & Graphic Icon Tokens
    public static let brandTitleLight = AppTypography.scaledFont(size: 26, weight: .light, design: .default)
    public static let brandTitleBold = AppTypography.scaledFont(size: 26, weight: .bold, design: .default)
    public static let iconMini = AppTypography.scaledFont(size: 10, weight: .bold, design: .default)
    public static let iconSmall = AppTypography.scaledFont(size: 12, weight: .medium, design: .default)
    public static let iconMedium = AppTypography.scaledFont(size: 16, weight: .semibold, design: .default)
    public static let iconLarge = AppTypography.scaledFont(size: 24, weight: .medium, design: .default)
    public static let iconHero = AppTypography.scaledFont(size: 32, weight: .regular, design: .default)
    public static let iconEmptyState = AppTypography.scaledFont(size: 38, weight: .regular, design: .default)
    public static let iconDocumentPreview = AppTypography.scaledFont(size: 64, weight: .regular, design: .default)
}

public struct AppInputModifier: ViewModifier {
    public func body(content: Content) -> some View {
        content
            .font(AppTypography.formInput)
    }
}

public extension View {
    func appInputStyle() -> some View {
        modifier(AppInputModifier())
    }
}
