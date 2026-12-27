import SwiftUI

/// Trade detail view implementing Apple Human Interface Guidelines:
/// High contrast, breathable card containers, balanced 2-column metric tiles,
/// and design DNA 100% unified with DashboardView.
public struct TradeDetailView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var env: AppEnvironment
    @ObservedObject private var dataStore = TradeDataStore.shared
    
    let isModal: Bool
    @State var trade: Trade
    @State private var showReplayView: Bool = false
    @State private var showEditTradeSheet: Bool = false
    @State private var showEditTargetsSheet: Bool = false
    @State private var showAICoachSheet: Bool = false
    @State private var showDeleteAlert: Bool = false
    @State private var noteContent: String = ""
    @State private var selectedPlaybookId: String = ""
    
    public init(trade: Trade, isModal: Bool = false) {
        self.isModal = isModal
        self._trade = State(initialValue: trade)
        let cleanNote: String = {
            guard let notes = trade.notes else { return "" }
            if notes.hasPrefix("Position synced from") { return "" }
            return notes
        }()
        self._noteContent = State(initialValue: cleanNote)
        self._selectedPlaybookId = State(initialValue: trade.playbookId ?? "")
    }
    
    private var isSyncedTrade: Bool {
        dataStore.isSyncedTrade(trade)
    }

    private var ticketDisplay: String? {
        if let firstId = trade.executionIds.first, !firstId.isEmpty {
            return Formatters.formatEntityId(firstId)
        }
        return nil
    }
    
    private var tradeDurationString: String? {
        guard let closedAt = trade.closedAt else { return "Open" }
        let diff = closedAt.timeIntervalSince(trade.openedAt)
        if diff <= 0 { return "< 1m" }
        let mins = Int(diff / 60)
        let hours = mins / 60
        let days = hours / 24
        if days > 0 {
            let remHours = hours % 24
            return remHours > 0 ? "\(days)d \(remHours)h" : "\(days)d"
        } else if hours > 0 {
            let remMins = mins % 60
            return remMins > 0 ? "\(hours)h \(remMins)m" : "\(hours)h"
        } else {
            return "\(max(1, mins))m"
        }
    }
    
    private var fills: [Execution] {
        dataStore.executions
            .filter { trade.executionIds.contains($0.id) }
            .sorted { $0.executedAt < $1.executedAt }
    }
    
    private var activeVolume: Decimal {
        (trade.status == .open && trade.openQuantity > 0) ? trade.openQuantity : trade.quantity
    }
    
    // Risk calculations
    private var riskAmount: Decimal? {
        guard let sl = trade.stopLoss, trade.avgEntry > 0, activeVolume > 0 else { return nil }
        if trade.isStopLossInProfit || trade.isStopLossAtBreakeven {
            return 0
        }
        guard let gross = AssetContractEngine.calculateGrossPnl(
            symbol: trade.symbol,
            direction: trade.direction,
            quantity: activeVolume,
            entryPrice: trade.avgEntry,
            exitPrice: sl,
            customMultiplier: AssetContractEngine.customMultiplier(for: trade.symbol, multipliers: dataStore.multipliers),
            conversionRates: dataStore.currencyConversion.rates,
            reportingCurrency: env.currentCurrency
        ) else { return nil }
        return abs(gross)
    }
    
    private var lockedProfitAmount: Decimal? {
        guard trade.isStopLossInProfit, let sl = trade.stopLoss, trade.avgEntry > 0, activeVolume > 0 else { return nil }
        guard let gross = AssetContractEngine.calculateGrossPnl(
            symbol: trade.symbol,
            direction: trade.direction,
            quantity: activeVolume,
            entryPrice: trade.avgEntry,
            exitPrice: sl,
            customMultiplier: AssetContractEngine.customMultiplier(for: trade.symbol, multipliers: dataStore.multipliers),
            conversionRates: dataStore.currencyConversion.rates,
            reportingCurrency: env.currentCurrency
        ) else { return nil }
        return max(0, gross)
    }
    
    private var targetAmount: Decimal? {
        guard let tp = trade.profitTarget, trade.avgEntry > 0, activeVolume > 0 else { return nil }
        guard let gross = AssetContractEngine.calculateGrossPnl(
            symbol: trade.symbol,
            direction: trade.direction,
            quantity: activeVolume,
            entryPrice: trade.avgEntry,
            exitPrice: tp,
            customMultiplier: AssetContractEngine.customMultiplier(for: trade.symbol, multipliers: dataStore.multipliers),
            conversionRates: dataStore.currencyConversion.rates,
            reportingCurrency: env.currentCurrency
        ) else { return nil }
        return max(0, gross)
    }
    
    private var realizedR: Decimal? {
        guard let sl = trade.stopLoss, let exit = trade.avgExit, trade.avgEntry > 0 else { return nil }
        if trade.isStopLossInProfit || trade.isStopLossAtBreakeven {
            return nil
        }
        let riskPerUnit = abs(trade.avgEntry - sl)
        guard riskPerUnit > 0 else { return nil }
        let gainPerUnit = (trade.direction == .long) ? (exit - trade.avgEntry) : (trade.avgEntry - exit)
        return gainPerUnit / riskPerUnit
    }
    
    private var plannedR: Decimal? {
        guard let sl = trade.stopLoss, let tp = trade.profitTarget, trade.avgEntry > 0 else { return nil }
        if trade.isStopLossInProfit || trade.isStopLossAtBreakeven {
            return nil
        }
        let riskPerUnit = abs(trade.avgEntry - sl)
        guard riskPerUnit > 0 else { return nil }
        let targetPerUnit = abs(tp - trade.avgEntry)
        return targetPerUnit / riskPerUnit
    }
    
    // MARK: - Main Body
    public var body: some View {
        ScrollView {
            LazyVStack(spacing: 12) {
                // 1. Hero Overview Card
                TradeDetailHeroCard(
                    trade: trade,
                    durationString: tradeDurationString
                )
                
                // 2. Financial & Execution Performance (2x3 Balanced Tiles)
                TradeDetailMetricsCard(
                    trade: trade,
                    durationString: tradeDurationString,
                    ticketDisplay: ticketDisplay,
                    reportingCurrency: env.currentCurrency,
                    timeZone: env.currentTimeZone
                )
                
                // 2b. Partial Exits Breakdown (if partial closes occurred)
                if !trade.exits.isEmpty || trade.isPartiallyClosed {
                    partialExitsCard
                }
                
                // 3. Risk Management & Targets (2x2 Balanced Tiles + Visual Bar)
                TradeDetailRiskCard(
                    trade: trade,
                    riskAmount: riskAmount,
                    lockedProfit: lockedProfitAmount,
                    targetAmount: targetAmount,
                    realizedR: realizedR,
                    plannedR: plannedR,
                    reportingCurrency: env.currentCurrency,
                    onEditTargets: { showEditTargetsSheet = true }
                )
                
                // 4. Discipline, Rating & Strategy Review
                TradeDetailDisciplineCard(
                    trade: $trade,
                    selectedPlaybookId: $selectedPlaybookId,
                    playbooks: dataStore.playbooks,
                    playbookAssessments: dataStore.playbookAssessments,
                    onUpdate: persistTradeUpdates,
                    onToggleRule: { pbId, rule, isFollowed in
                        dataStore.setRuleAssessment(
                            tradeKey: trade.key,
                            playbookId: pbId,
                            rule: rule,
                            followed: isFollowed
                        )
                    }
                )
                
                // 5. Journal Notes
                TradeDetailNotesCard(
                    noteContent: $noteContent,
                    onSave: persistTradeUpdates
                )
                
                // 6. Attachments & Screenshots
                attachmentsSection
                
                // 7. Actions (AI Coach, Replay, Edit, Delete)
                tradeActionsSection
                    .padding(.top, 4)
            }
            .padding(.horizontal, 14)
            .padding(.top, 8)
            .padding(.bottom, 48)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(AppColors.background)
        .navigationTitle(trade.symbol)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                if isModal {
                    ModalDismissButton { dismiss() }
                } else {
                    ModalBackButton { dismiss() }
                }
            }.withoutSharedGlass()
            
            ToolbarItem(placement: .topBarTrailing) {
                HStack(spacing: 8) {
                    ModalIconButton(icon: "sparkles", color: AppColors.brand, label: "AI Coach") {
                        showAICoachSheet = true
                    }
                    
                    ModalIconButton(icon: "pencil", color: AppColors.secondaryText, label: "Edit trade") {
                        showEditTradeSheet = true
                    }
                }
            }.withoutSharedGlass()
        }
        .interactiveEdgeBack(onBack: isModal ? nil : { dismiss() })
        .enableNativePopGesture()
        .sheet(isPresented: $showAICoachSheet) {
            TradeAICoachSheet(trade: trade) { updated in
                applyUpdatedTrade(updated, forceNotes: true)
            }
            .presentationDetents([.large])
            .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showReplayView) {
            TradeReplayView(trade: trade, executions: fills, isModal: true)
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
        }
        .appConfirmationAlert(
            isPresented: $showDeleteAlert,
            title: "Delete trade \(trade.symbol)?",
            message: "This trade and its associated executions will be permanently removed.",
            confirmTitle: "Delete permanently"
        ) {
            guard !dataStore.isSyncedTrade(trade) else { return }
            dataStore.deleteTrade(key: trade.key)
            dismiss()
        }
        .sheet(isPresented: $showEditTargetsSheet) {
            EditTargetsSheet(trade: trade) { updated in
                self.trade = updated
            }
            .id(trade)
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showEditTradeSheet) {
            EditManualTradeSheet(trade: trade) { updated in
                applyUpdatedTrade(updated, forceNotes: true)
            }
            .id(trade)
        }
        .onChange(of: dataStore.trades) { _, newTrades in
            if let fresh = newTrades.first(where: { $0.key == trade.key }) {
                applyUpdatedTrade(fresh, forceNotes: false)
            }
        }
    }

    private func cleanedNote(_ notes: String?) -> String {
        guard let notes else { return "" }
        if notes.hasPrefix("Position synced from") { return "" }
        return notes
    }

    @ViewBuilder
    private var tradeActionsSection: some View {
        let isTradeOpen = trade.status == .open || trade.closedAt == nil
        VStack(spacing: 8) {
            AppSecondaryButton(
                isTradeOpen ? "AI Trade Coach • Live Advisory" : "AI Trade Coach • Post-Mortem",
                icon: "sparkles",
                fullWidth: true,
                height: 38
            ) {
                showAICoachSheet = true
            }

            HStack(spacing: 8) {
                AppSecondaryButton("Replay", icon: "play.fill", fullWidth: true, height: 36) {
                    showReplayView = true
                }
                AppSecondaryButton("Edit Trade", icon: "pencil", fullWidth: true, height: 36) {
                    showEditTradeSheet = true
                }
            }

            if !isSyncedTrade {
                AppDestructiveButton("Delete Trade", icon: "trash", fullWidth: true, height: 34) {
                    guard !isSyncedTrade else { return }
                    showDeleteAlert = true
                }
            }
        }
    }

    /// Keeps the local draft note when the store changes externally; explicit saves always overwrite it.
    private func applyUpdatedTrade(_ updated: Trade, forceNotes: Bool) {
        let previousCleaned = cleanedNote(trade.notes)
        let freshCleaned = cleanedNote(updated.notes)
        if forceNotes || noteContent == previousCleaned {
            noteContent = freshCleaned
        }
        selectedPlaybookId = updated.playbookId ?? ""
        self.trade = updated
    }
    
    // MARK: - 2b. Partial Exits Card
    private var partialExitsCard: some View {
        TradeFormCardContainer {
            VStack(alignment: .leading, spacing: 10) {
                AppSectionHeader("Partial exits & executions")
                
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Active Open Volume")
                            .font(AppTypography.caption)
                            .foregroundColor(AppColors.secondaryText)
                        Text("\(Formatters.formatDecimal(trade.openQuantity, maxDecimals: 3)) lots")
                            .font(AppTypography.statValueMedium)
                            .foregroundColor(trade.openQuantity > 0 ? AppColors.brand : AppColors.secondaryText)
                    }
                    
                    Spacer()
                    
                    VStack(alignment: .trailing, spacing: 2) {
                        Text("Closed Volume")
                            .font(AppTypography.caption)
                            .foregroundColor(AppColors.secondaryText)
                        Text("\(Formatters.formatDecimal(trade.closedQuantity, maxDecimals: 3)) lots")
                            .font(AppTypography.statValueMedium)
                            .foregroundColor(AppColors.primaryText)
                    }
                }
                .padding(.vertical, 2)
                
                if !trade.exits.isEmpty {
                    Divider().background(AppColors.border.opacity(0.4))
                    
                    VStack(spacing: 8) {
                        ForEach(Array(trade.exits.enumerated()), id: \.offset) { idx, exit in
                            HStack {
                                HStack(spacing: 6) {
                                    AppBadge("#\(idx + 1)", variant: .secondary)
                                    Text("\(Formatters.formatDecimal(exit.quantity, maxDecimals: 2)) lots")
                                        .font(AppTypography.bodyMedium)
                                        .foregroundColor(AppColors.primaryText)
                                }
                                
                                Spacer()
                                
                                Text(Formatters.formatPnL(exit.grossPnl, currency: env.currentCurrency))
                                    .font(AppTypography.bodyBold)
                                    .foregroundColor(Formatters.pnlColor(exit.grossPnl))
                            }
                        }
                    }
                }
            }
        }
    }
    
    // MARK: - 6. Attachments & Screenshots
    private var attachmentsSection: some View {
        TradeFormCardContainer {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .center) {
                    Text("CHART SCREENSHOTS")
                        .font(AppTypography.cardHeaderUppercase)
                        .foregroundColor(AppColors.secondaryText)
                        .tracking(0.5)
                    Spacer()
                }
                
                AttachmentsSectionView(
                    ownerType: "trade",
                    ownerId: trade.key,
                    title: ""
                )
            }
        }
    }
    
    // MARK: - Persistence Helper
    private func persistTradeUpdates() {
        let trimmedNote = noteContent.trimmingCharacters(in: .whitespacesAndNewlines)
        let notesToSave = trimmedNote.isEmpty || trimmedNote.hasPrefix("Position synced from") ? nil : trimmedNote
        
        dataStore.updateTradeAnnotations(
            key: trade.key,
            notes: notesToSave,
            tags: trade.tags,
            mistakes: trade.mistakes,
            stopLoss: trade.stopLoss,
            profitTarget: trade.profitTarget,
            rating: trade.rating,
            playbookId: selectedPlaybookId.isEmpty ? nil : selectedPlaybookId,
            reviewedAt: Date()
        )
        
        if let updated = dataStore.trades.first(where: { $0.key == trade.key }) {
            applyUpdatedTrade(updated, forceNotes: true)
        }
    }
}
