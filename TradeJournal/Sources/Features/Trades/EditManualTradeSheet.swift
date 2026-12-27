import SwiftUI

/// Sheet for editing any trade (manual or reconstructed) with full CRUD support
/// Standardized with Apple HIG and modular trade form components.
public struct EditManualTradeSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var env: AppEnvironment
    @ObservedObject private var dataStore = TradeDataStore.shared
    
    public let trade: Trade
    public var onSave: ((Trade) -> Void)?
    
    @State private var symbol: String
    @State private var direction: TradeDirection
    @State private var isClosed: Bool
    @State private var quantityText: String
    @State private var entryPriceText: String
    @State private var exitPriceText: String
    @State private var openedAt: Date
    @State private var closedAt: Date
    @State private var feeText: String
    @State private var stopLossText: String
    @State private var profitTargetText: String
    @State private var selectedPlaybookId: String
    @State private var ruleAssessments: [String: Bool] = [:]
    @State private var initialRuleAssessments: [String: Bool] = [:]
    @State private var didLoadAssessments: Bool = false
    @State private var rating: Int
    @State private var notes: String
    @State private var tags: [String]
    @State private var mistakes: [String]
    @State private var showCryptoSymbols: Bool = false
    @State private var errorMessage: String? = nil
    
    public init(trade: Trade, onSave: ((Trade) -> Void)? = nil) {
        self.trade = trade
        self.onSave = onSave
        
        _symbol = State(initialValue: trade.symbol)
        _direction = State(initialValue: trade.direction)
        _isClosed = State(initialValue: trade.closedAt != nil || trade.avgExit != nil || trade.status.isClosed)
        _quantityText = State(initialValue: Formatters.formatDecimalInput(trade.quantity, maxDecimals: 4))
        _entryPriceText = State(initialValue: Formatters.formatDecimalInput(trade.avgEntry, maxDecimals: 5))
        _exitPriceText = State(initialValue: Formatters.formatDecimalInput(trade.avgExit, maxDecimals: 5))
        _openedAt = State(initialValue: trade.openedAt)
        _closedAt = State(initialValue: trade.closedAt ?? trade.openedAt)
        _feeText = State(initialValue: Formatters.formatDecimalInput(trade.fees, maxDecimals: 2))
        _stopLossText = State(initialValue: Formatters.formatDecimalInput(trade.stopLoss, maxDecimals: 5))
        _profitTargetText = State(initialValue: Formatters.formatDecimalInput(trade.profitTarget, maxDecimals: 5))
        _selectedPlaybookId = State(initialValue: trade.playbookId ?? "")
        _rating = State(initialValue: trade.rating ?? 0)
        _notes = State(initialValue: trade.notes ?? "")
        _tags = State(initialValue: trade.tags)
        _mistakes = State(initialValue: trade.mistakes)
    }
    
    private var quantity: Decimal {
        Decimal(string: quantityText.replacingOccurrences(of: ",", with: ".")) ?? 0
    }
    
    private var entryPrice: Decimal {
        Decimal(string: entryPriceText.replacingOccurrences(of: ",", with: ".")) ?? 0
    }
    
    private var exitPrice: Decimal? {
        guard isClosed, !exitPriceText.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        return Decimal(string: exitPriceText.replacingOccurrences(of: ",", with: "."))
    }
    
    private var fee: Decimal {
        Decimal(string: feeText.replacingOccurrences(of: ",", with: ".")) ?? 0
    }
    
    private var stopLoss: Decimal? {
        guard !stopLossText.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        return Decimal(string: stopLossText.replacingOccurrences(of: ",", with: "."))
    }
    
    private var profitTarget: Decimal? {
        guard !profitTargetText.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        return Decimal(string: profitTargetText.replacingOccurrences(of: ",", with: "."))
    }
    
    private var symbolSpec: AssetContractEngine.SymbolSpec {
        AssetContractEngine.spec(for: symbol)
    }
    
    private var isSyncedTrade: Bool {
        dataStore.isSyncedTrade(trade)
    }
    
    private var accountName: String {
        dataStore.accounts.first(where: { $0.id == trade.accountId })?.name ??
        (trade.accountId.hasPrefix("the5ers_") ? "The5ers" : "Broker")
    }
    
    private var estimatedPnl: Decimal? {
        guard let exit = exitPrice, entryPrice > 0, quantity > 0 else { return nil }
        guard let gross = AssetContractEngine.calculateGrossPnl(
            symbol: symbol,
            direction: direction,
            quantity: quantity,
            entryPrice: entryPrice,
            exitPrice: exit,
            customMultiplier: AssetContractEngine.customMultiplier(for: symbol, multipliers: dataStore.multipliers),
            conversionRates: dataStore.currencyConversion.rates,
            reportingCurrency: dataStore.currencyConversion.reportingCurrency
        ) else { return nil }
        return gross - fee
    }
    
    private var estimatedDeltaText: String? {
        guard let exit = exitPrice, entryPrice > 0 else { return nil }
        return AssetContractEngine.formatDeltaText(
            symbol: symbol,
            entryPrice: entryPrice,
            exitPrice: exit,
            direction: direction
        )
    }
    
    public var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                        if isSyncedTrade {
                            HStack(spacing: 10) {
                                Image(systemName: "link.circle.fill")
                                    .font(AppTypography.cardHeader)
                                    .foregroundColor(AppColors.brand)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Broker Synced Trade (\(accountName))")
                                        .font(AppTypography.captionBold)
                                        .foregroundColor(AppColors.primaryText)
                                    Text("Financial execution fills are managed by your broker. Targets, strategy, playbook, and journal notes are fully editable.")
                                        .font(AppTypography.captionMicro)
                                        .foregroundColor(AppColors.secondaryText)
                                }
                                Spacer()
                            }
                            .appSubCardStyle(cornerRadius: 10, padding: 12)
                            .overlay(
                                RoundedRectangle(cornerRadius: 10)
                                    .stroke(AppColors.brand.opacity(0.2), lineWidth: 1)
                            )
                        }
                        
                        // Section 1: Asset & Direction
                        assetAndDirectionCard
                            .disabled(isSyncedTrade)
                            .opacity(isSyncedTrade ? 0.75 : 1.0)
                        
                        // Section 2: Position & Pricing
                        positionAndPricingCard
                            .disabled(isSyncedTrade)
                            .opacity(isSyncedTrade ? 0.75 : 1.0)
                        
                        // Section 3: Execution Timestamps
                        TradeTimestampsCard(openedAt: $openedAt, closedAt: $closedAt, isClosed: isClosed)
                            .disabled(isSyncedTrade)
                            .opacity(isSyncedTrade ? 0.75 : 1.0)
                        
                        // Section 4: Risk & Playbook Checklist (Always Editable)
                        riskAndPlaybookCard
                        
                        // Section 5: Discipline & Notes (Always Editable)
                        TradeDisciplineAndNotesCard(
                            rating: $rating,
                            mistakes: $mistakes,
                            tags: $tags,
                            notes: $notes
                        )
                        
                        if let err = errorMessage {
                            Text(err)
                                .font(AppTypography.caption)
                                .foregroundColor(AppColors.loss)
                                .frame(maxWidth: .infinity, alignment: .center)
                                .padding(.top, 4)
                        }
                    }
                    .padding(16)
                    .padding(.bottom, 24)
                }
                .scrollDismissesKeyboard(.interactively)
                .background(AppColors.background)
                .navigationTitle("Edit Trade")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        ModalSecondaryButton("Cancel") {
                            dismiss()
                        }
                    }.withoutSharedGlass()
                    
                    ToolbarItem(placement: .confirmationAction) {
                        ModalPrimaryButton("Save", isEnabled: isValid) {
                            saveChanges()
                        }
                    }.withoutSharedGlass()
                }
            }
            .onAppear {
                loadExistingAssessments()
            }
        }
    
    private func loadExistingAssessments() {
        guard !didLoadAssessments else { return }
        didLoadAssessments = true
        var loaded: [String: Bool] = [:]
        for assessment in dataStore.playbookAssessments where assessment.tradeKey == trade.key {
            loaded[assessment.rule] = assessment.followed
        }
        initialRuleAssessments = loaded
        ruleAssessments = loaded
    }
    
    // MARK: - 1. Asset & Direction Card
    private var assetAndDirectionCard: some View {
        TradeFormCardContainer {
            VStack(alignment: .leading, spacing: 14) {
                Text("ASSET & DIRECTION")
                    .font(AppTypography.cardHeaderUppercase)
                    .foregroundColor(AppColors.secondaryText)
                    .tracking(0.5)
                
                // Direction Selector
                AppBinarySegmentedToggle(
                    selection: $direction,
                    firstOption: .long,
                    firstTitle: "BUY / LONG",
                    firstIcon: "arrow.up.right",
                    firstActiveColor: AppColors.profit,
                    secondOption: .short,
                    secondTitle: "SELL / SHORT",
                    secondIcon: "arrow.down.right",
                    secondActiveColor: AppColors.loss
                )
                
                TradeSymbolSelector(symbol: $symbol, showCryptoSymbols: $showCryptoSymbols)
            }
        }
    }
    
    // MARK: - 2. Position & Pricing Card
    private var positionAndPricingCard: some View {
        TradeFormCardContainer {
            VStack(alignment: .leading, spacing: 14) {
                Text("POSITION & PRICING")
                    .font(AppTypography.cardHeaderUppercase)
                    .foregroundColor(AppColors.secondaryText)
                    .tracking(0.5)
                
                AppToggleRow(
                    "Trade is Closed",
                    subtitle: isClosed ? "Calculates realized net P&L and metrics" : "Tracked as an open position",
                    isOn: $isClosed
                )
                
                Divider().background(AppColors.border.opacity(0.5))
                
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                    TradeNumericInputBlock(
                        title: "Quantity / Lots",
                        subtitle: symbolSpec.lotDescription,
                        text: $quantityText,
                        placeholder: "0.25"
                    )
                    TradeNumericInputBlock(
                        title: "Entry Price",
                        subtitle: "\(symbolSpec.defaultDecimals) decimals",
                        text: $entryPriceText,
                        placeholder: symbolSpec.pricePlaceholder
                    )
                    if isClosed {
                        TradeNumericInputBlock(
                            title: "Exit Price",
                            subtitle: "\(symbolSpec.defaultDecimals) decimals",
                            text: $exitPriceText,
                            placeholder: symbolSpec.pricePlaceholder
                        )
                    }
                    TradeNumericInputBlock(
                        title: "Fees & Commission",
                        subtitle: "Total fees",
                        text: $feeText,
                        placeholder: "0.00"
                    )
                }
                
                TradeEstimatedPnlBanner(
                    estimatedPnl: estimatedPnl,
                    estimatedDeltaText: estimatedDeltaText,
                    symbolSpec: symbolSpec,
                    quantity: quantity,
                    reportingCurrency: env.currentCurrency
                )
            }
        }
    }
    
    // MARK: - 3. Risk & Playbook Card
    private var riskAndPlaybookCard: some View {
        TradeFormCardContainer {
            VStack(alignment: .leading, spacing: 12) {
                Text("STRATEGY & PLAYBOOK")
                    .font(AppTypography.cardHeaderUppercase)
                    .foregroundColor(AppColors.secondaryText)
                    .tracking(0.5)
                
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                    TradeNumericInputBlock(
                        title: "Stop Loss (Price)",
                        subtitle: "\(symbolSpec.defaultDecimals) decimals",
                        text: $stopLossText,
                        placeholder: "Optional"
                    )
                    TradeNumericInputBlock(
                        title: "Profit Target (Price)",
                        subtitle: "\(symbolSpec.defaultDecimals) decimals",
                        text: $profitTargetText,
                        placeholder: "Optional"
                    )
                }
                
                TradePlaybookRulesCard(
                    selectedPlaybookId: $selectedPlaybookId,
                    ruleAssessments: $ruleAssessments,
                    playbooks: dataStore.playbooks
                )
            }
        }
    }
    
    // MARK: - Validation & Save
    private var isValid: Bool {
        !symbol.trimmingCharacters(in: .whitespaces).isEmpty &&
        quantity > 0 &&
        entryPrice > 0 &&
        (!isClosed || (exitPrice.map { $0 > 0 } ?? false))
    }
    
    private var hasExecutionParametersChanged: Bool {
        if isSyncedTrade { return false }
        let cleanSymbol = symbol.uppercased().trimmingCharacters(in: .whitespaces)
        if trade.symbol != cleanSymbol { return true }
        if trade.direction != direction { return true }
        if trade.quantity != quantity { return true }
        if trade.avgEntry != entryPrice { return true }
        if trade.avgExit != (isClosed ? exitPrice : nil) { return true }
        if abs(trade.openedAt.timeIntervalSince(openedAt)) > 2 { return true }
        if trade.fees != fee { return true }
        if let origClose = trade.closedAt {
            if !isClosed { return true }
            if abs(origClose.timeIntervalSince(closedAt)) > 2 { return true }
        } else if isClosed {
            return true
        }
        return false
    }

    private func normalizedNotes(_ value: String?) -> String? {
        guard let raw = value else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed.hasPrefix("Position synced from") { return nil }
        return trimmed
    }

    private func normalizedPlaybook(_ value: String?) -> String? {
        guard let raw = value, !raw.isEmpty else { return nil }
        return raw
    }

    private func saveChanges() {
        guard isValid else {
            errorMessage = "Please enter valid symbol, quantity, and price."
            return
        }
        
        let cleanSymbol = symbol.uppercased().trimmingCharacters(in: .whitespaces)
        let finalNotes = normalizedNotes(notes)
        let finalPlaybookId = normalizedPlaybook(selectedPlaybookId)

        // Compare against the snapshot captured at presentation time so we only write
        // fields the user actually edited. Everything else is merged from the freshest
        // store copy (which may include concurrent Realtime/AI/user edits).
        let originalQuantityText = Formatters.formatDecimalInput(trade.quantity, maxDecimals: 4)
        let originalEntryPriceText = Formatters.formatDecimalInput(trade.avgEntry, maxDecimals: 5)
        let originalExitPriceText = Formatters.formatDecimalInput(trade.avgExit, maxDecimals: 5)
        let originalFeeText = Formatters.formatDecimalInput(trade.fees, maxDecimals: 2)
        let originalStopLossText = Formatters.formatDecimalInput(trade.stopLoss, maxDecimals: 5)
        let originalProfitTargetText = Formatters.formatDecimalInput(trade.profitTarget, maxDecimals: 5)
        let originalIsClosed = trade.closedAt != nil || trade.avgExit != nil || trade.status.isClosed
        let originalClosedAt = trade.closedAt ?? trade.openedAt
        let originalNotes = normalizedNotes(trade.notes)
        let originalPlaybookId = normalizedPlaybook(trade.playbookId)

        let symbolEdited = trade.symbol != cleanSymbol
        let directionEdited = trade.direction != direction
        let quantityEdited = quantityText != originalQuantityText && quantity != trade.quantity
        let entryPriceEdited = entryPriceText != originalEntryPriceText && entryPrice != trade.avgEntry
        let feesEdited = feeText != originalFeeText && fee != trade.fees
        let closedStateEdited = isClosed != originalIsClosed
        let exitPriceEdited = closedStateEdited || (exitPriceText != originalExitPriceText && (isClosed ? exitPrice : nil) != trade.avgExit)
        let closedAtEdited = closedStateEdited || abs(originalClosedAt.timeIntervalSince(closedAt)) > 2
        let openedAtEdited = abs(trade.openedAt.timeIntervalSince(openedAt)) > 2

        let notesEdited = finalNotes != originalNotes
        let tagsEdited = tags != trade.tags
        let mistakesEdited = mistakes != trade.mistakes
        let ratingEdited = (rating > 0 ? rating : nil) != trade.rating
        let stopLossEdited = stopLossText != originalStopLossText
        let profitTargetEdited = profitTargetText != originalProfitTargetText
        let playbookEdited = finalPlaybookId != originalPlaybookId
        let annotationEdited = notesEdited || tagsEdited || mistakesEdited || ratingEdited ||
            stopLossEdited || profitTargetEdited || playbookEdited

        let changedRuleAssessments = ruleAssessments.filter { initialRuleAssessments[$0.key] != $0.value }
        let executionChanged = !isSyncedTrade && (
            symbolEdited || directionEdited || quantityEdited || entryPriceEdited ||
            feesEdited || closedStateEdited || exitPriceEdited || closedAtEdited || openedAtEdited
        )

        guard let latest = dataStore.trades.first(where: { $0.key == trade.key }) else {
            // The trade was deleted while this sheet was open; never recreate it implicitly.
            dismiss()
            return
        }

        if !executionChanged && !annotationEdited && changedRuleAssessments.isEmpty {
            onSave?(latest)
            dismiss()
            return
        }

        let mergedNotes = notesEdited ? finalNotes : latest.notes
        let mergedTags = tagsEdited ? tags : latest.tags
        let mergedMistakes = mistakesEdited ? mistakes : latest.mistakes
        let mergedRating = ratingEdited ? (rating > 0 ? rating : nil) : latest.rating
        let mergedStopLoss = stopLossEdited ? stopLoss : latest.stopLoss
        let mergedProfitTarget = profitTargetEdited ? profitTarget : latest.profitTarget
        let mergedPlaybookId = playbookEdited ? finalPlaybookId : latest.playbookId
        let mergedReviewedAt = annotationEdited ? Date() : latest.reviewedAt

        var savedKey = trade.key
        if executionChanged {
            // Truly a manual trade whose financial fills were edited by the user.
            // Preserve untouched execution fields from the freshest store copy.
            let mergedExitPrice: Decimal? = (closedStateEdited || exitPriceEdited)
                ? (isClosed ? exitPrice : nil)
                : latest.avgExit
            let mergedClosedAt: Date? = (closedStateEdited || closedAtEdited)
                ? (isClosed ? closedAt : nil)
                : latest.closedAt
            let mergedSymbol = symbolEdited ? cleanSymbol : latest.symbol
            let mergedDirection = directionEdited ? direction : latest.direction
            let mergedQuantity = quantityEdited ? quantity : latest.quantity
            let mergedEntryPrice = entryPriceEdited ? entryPrice : latest.avgEntry
            let mergedFee = feesEdited ? fee : latest.fees
            let mergedOpenedAt = openedAtEdited ? openedAt : latest.openedAt

            var failed = false
            savedKey = dataStore.updateManualTrade(
                key: trade.key,
                symbol: mergedSymbol,
                direction: mergedDirection,
                quantity: mergedQuantity,
                entryPrice: mergedEntryPrice,
                exitPrice: mergedExitPrice,
                openedAt: mergedOpenedAt,
                closedAt: mergedClosedAt,
                fee: mergedFee,
                notes: mergedNotes,
                tags: mergedTags,
                mistakes: mergedMistakes,
                rating: mergedRating,
                stopLoss: mergedStopLoss,
                profitTarget: mergedProfitTarget,
                playbookId: mergedPlaybookId,
                onConversionFailure: { failed = true }
            )
            if failed {
                errorMessage = "Cannot save trade. Check exchange rates and execution prices."
                return
            }
        } else {
            // Synced trade OR manual trade where only annotations/targets changed
            // Safely update annotations in-place WITHOUT touching executions or rebuilding account!
            dataStore.updateTradeAnnotations(
                key: trade.key,
                notes: mergedNotes,
                tags: mergedTags,
                mistakes: mergedMistakes,
                stopLoss: mergedStopLoss,
                profitTarget: mergedProfitTarget,
                rating: mergedRating,
                playbookId: mergedPlaybookId,
                reviewedAt: mergedReviewedAt
            )
            savedKey = trade.key
        }
        
        // Save only rule assessments changed in this sheet. Rebuilt manual trades can get a new key.
        if let assessmentPlaybookId = mergedPlaybookId, !assessmentPlaybookId.isEmpty {
            for (rule, followed) in changedRuleAssessments {
                dataStore.setRuleAssessment(
                    tradeKey: savedKey,
                    playbookId: assessmentPlaybookId,
                    rule: rule,
                    followed: followed
                )
            }
        }
        
        // Return updated trade using the resolved identity key.
        if let updated = dataStore.trades.first(where: { $0.key == savedKey }) {
            onSave?(updated)
        } else if let updated = dataStore.trades.first(where: { $0.key == trade.key }) {
            onSave?(updated)
        }
        
        dismiss()
    }
}
