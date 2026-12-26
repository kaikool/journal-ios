import SwiftUI
import UniformTypeIdentifiers

/// Trade statement import view supporting CSV file uploads, reconciliation, and preview.
/// Ported 1:1 from `source-repo/apps/web/src/app/import/page.tsx`
public struct ImportStatementView: View {
    @EnvironmentObject private var env: AppEnvironment
    @ObservedObject private var dataStore = TradeDataStore.shared
    
    @State private var isFileImporterPresented = false
    @State private var importedFileName: String? = nil
    @State private var csvContent: String = ""
    @State private var previewResult: ImportPreview? = nil
    @State private var previewAccountId: String? = nil
    @State private var isImportSuccess = false
    @State private var successCount = 0
    @State private var importError: String? = nil
    @State private var isParsing: Bool = false
    @State private var parsingTask: Task<Void, Never>? = nil
    
    public init() {}

    private var selectableAccounts: [Account] {
        dataStore.accounts.filter { !dataStore.isSyncedAccount($0.id) }
    }

    private var selectedAccountIsSynced: Bool {
        dataStore.isSyncedAccount(dataStore.selectedAccountId)
    }
    
    // MARK: - Apple HIG Card Container
    private func cardContainer<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        content().appCardStyle(cornerRadius: 16)
    }
    
    public var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: 14) {
                    // Target Account Selector
                    cardContainer {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 6) {
                                Image(systemName: "creditcard")
                                    .font(AppTypography.captionBold)
                                    .foregroundColor(AppColors.brand)
                                Text("Target Account")
                                    .font(AppTypography.captionBold)
                                    .foregroundColor(AppColors.secondaryText)
                            }
                            
                            let selectedAcc = dataStore.accounts.first(where: { $0.id == dataStore.selectedAccountId })
                            let selectedIsSynced = selectedAcc.map { dataStore.isSyncedAccount($0.id) } ?? selectedAccountIsSynced
                            let label = selectedAcc.map { selectedIsSynced ? "\($0.name) (broker synced — unavailable)" : "\($0.name) (\($0.currency))" } ?? "Select account"
                            
                            AppleMenuChip(
                                selectionText: label,
                                icon: "creditcard"
                            ) {
                                let accounts = selectableAccounts
                                if accounts.isEmpty {
                                    Text("No manual accounts available")
                                } else {
                                    ForEach(accounts) { acc in
                                        Button("\(acc.name) (\(acc.currency))") {
                                            dataStore.selectedAccountId = acc.id
                                        }
                                    }
                                }
                            }

                            if selectedIsSynced {
                                HStack(spacing: 6) {
                                    Image(systemName: "exclamationmark.triangle.fill")
                                        .font(AppTypography.caption)
                                        .foregroundColor(AppColors.warning)
                                    Text("Broker-synced accounts are managed by the broker/EA and cannot accept manual statement imports.")
                                        .font(AppTypography.captionMicro)
                                        .foregroundColor(AppColors.secondaryText)
                                }
                            }
                        }
                    }
                    
                    // Upload / Select Box (Apple HIG Drop Zone)
                    cardContainer {
                        VStack(spacing: 14) {
                            ZStack {
                                Circle()
                                    .fill(AppColors.brand.opacity(0.12))
                                    .frame(width: 64, height: 64)
                                Image(systemName: "doc.badge.plus")
                                    .font(AppTypography.displayHeroLarge)
                                    .foregroundColor(AppColors.brand)
                            }
                            .padding(.top, 4)
                            
                            if let fileName = importedFileName {
                                VStack(spacing: 4) {
                                    Text("Selected File")
                                        .font(AppTypography.caption)
                                        .foregroundColor(AppColors.secondaryText)
                                    Text(fileName)
                                        .font(AppTypography.headline)
                                        .foregroundColor(AppColors.primaryText)
                                }
                            } else {
                                VStack(spacing: 4) {
                                    Text("Choose trade statement (.csv)")
                                        .font(AppTypography.headline)
                                        .foregroundColor(AppColors.primaryText)
                                    Text("Standard columns: Symbol, Side (Buy/Sell), Quantity, Price, Fee, Date. MetaTrader 4/5 statements (Open Time, Volume, Commission, Swap) and cTrader / TradingView exports are detected automatically.")
                                        .font(AppTypography.caption)
                                        .foregroundColor(AppColors.secondaryText)
                                        .multilineTextAlignment(.center)
                                        .padding(.horizontal, 8)
                                }
                            }
                            
                            AppPrimaryButton("Choose CSV File", icon: "folder", isEnabled: !selectedAccountIsSynced) {
                                isFileImporterPresented = true
                            }
                            .padding(.bottom, 4)
                        }
                        .frame(maxWidth: .infinity)
                    }
                    
                    // Read / pick problems are shown, not only logged: nothing else tells the user why nothing happened.
                    if let importError = importError {
                        cardContainer {
                            HStack(spacing: 12) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .foregroundColor(AppColors.loss)
                                Text(importError)
                                    .font(AppTypography.caption)
                                    .foregroundColor(AppColors.loss)
                            }
                        }
                    }
                    
                    if isParsing {
                        cardContainer {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("Parsing statement...")
                                    .font(AppTypography.caption)
                                    .foregroundColor(AppColors.secondaryText)
                                AppSkeleton(height: 10)
                                AppSkeleton(height: 10)
                            }
                        }
                    }
                    
                    // Success Banner
                    if isImportSuccess {
                        cardContainer {
                            HStack(spacing: 12) {
                                Image(systemName: "checkmark.circle.fill")
                                    .font(AppTypography.displayMedium)
                                    .foregroundColor(AppColors.profit)
                                
                                VStack(alignment: .leading, spacing: 3) {
                                    Text("Import completed successfully!")
                                        .font(AppTypography.headline)
                                        .foregroundColor(AppColors.primaryText)
                                    Text("Added \(successCount) executions and updated trades.")
                                        .font(AppTypography.caption)
                                        .monospacedDigit()
                                        .foregroundColor(AppColors.secondaryText)
                                }
                                Spacer()
                            }
                        }
                    }
                    
                    // Preview Result
                    if let preview = previewResult {
                        VStack(spacing: 14) {
                            // Summary Grid
                            LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                                cardContainer {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text("Usable fills")
                                            .font(AppTypography.caption)
                                            .foregroundColor(AppColors.secondaryText)
                                        Text("\(preview.usableExecutions.count)")
                                            .font(AppTypography.financialNumber(size: 24, weight: .bold))
                                            .monospacedDigit()
                                            .foregroundColor(AppColors.profit)
                                    }
                                }
                                
                                cardContainer {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text("Duplicate fills")
                                            .font(AppTypography.caption)
                                            .foregroundColor(AppColors.secondaryText)
                                        Text("\(preview.duplicateCount)")
                                            .font(AppTypography.financialNumber(size: 24, weight: .bold))
                                            .monospacedDigit()
                                            .foregroundColor(AppColors.warning)
                                    }
                                }
                                
                                cardContainer {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text("Problem rows")
                                            .font(AppTypography.caption)
                                            .foregroundColor(AppColors.secondaryText)
                                        Text("\(preview.problems.count)")
                                            .font(AppTypography.financialNumber(size: 24, weight: .bold))
                                            .monospacedDigit()
                                            .foregroundColor(preview.problems.isEmpty ? AppColors.secondaryText : AppColors.loss)
                                    }
                                }
                                
                                cardContainer {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text("Total file rows")
                                            .font(AppTypography.caption)
                                            .foregroundColor(AppColors.secondaryText)
                                        Text("\(preview.totalRows)")
                                            .font(AppTypography.financialNumber(size: 24, weight: .bold))
                                            .monospacedDigit()
                                            .foregroundColor(AppColors.primaryText)
                                    }
                                }
                            }
                            
                            // Error / Problem details
                            if !preview.problems.isEmpty {
                                cardContainer {
                                    VStack(alignment: .leading, spacing: 10) {
                                        HStack(spacing: 6) {
                                            Image(systemName: "exclamationmark.triangle.fill")
                                                .foregroundColor(AppColors.loss)
                                            Text("Warnings & Problems (\(preview.problems.count))")
                                                .font(AppTypography.headline)
                                                .foregroundColor(AppColors.loss)
                                        }
                                        
                                        ForEach(preview.problems.prefix(5)) { p in
                                            HStack(alignment: .top, spacing: 6) {
                                                Text("Line \(p.lineNumber):")
                                                    .font(AppTypography.caption.bold())
                                                    .monospacedDigit()
                                                    .foregroundColor(AppColors.secondaryText)
                                                Text(p.reason)
                                                    .font(AppTypography.caption)
                                                    .foregroundColor(AppColors.primaryText)
                                            }
                                        }
                                        
                                        if preview.problems.count > 5 {
                                            Text("+ \(preview.problems.count - 5) more issues...")
                                                .font(AppTypography.caption)
                                                .foregroundColor(AppColors.secondaryText)
                                        }
                                    }
                                }
                            }
                            
                            // Sample Preview Rows
                            if !preview.usableExecutions.isEmpty {
                                cardContainer {
                                    VStack(alignment: .leading, spacing: 12) {
                                        HStack {
                                            Image(systemName: "list.clipboard")
                                                .font(AppTypography.headline)
                                                .foregroundColor(AppColors.brand)
                                            Text("Execution Preview (\(min(3, preview.usableExecutions.count))/\(preview.usableExecutions.count))")
                                                .font(AppTypography.headline)
                                                .foregroundColor(AppColors.primaryText)
                                        }
                                        
                                        ForEach(preview.usableExecutions.prefix(3)) { fill in
                                            HStack {
                                                VStack(alignment: .leading, spacing: 3) {
                                                    HStack(spacing: 6) {
                                                        Text(fill.symbol)
                                                            .font(AppTypography.bodyBold)
                                                            .foregroundColor(AppColors.primaryText)
                                                        AppBadge(
                                                            fill.side.rawValue.uppercased(),
                                                            variant: fill.side == .buy ? .brand : .warning
                                                        )
                                                    }
                                                    Text("Qty: \(Formatters.formatNumber(fill.quantity)) @ \(Formatters.price(fill.price))")
                                                        .font(AppTypography.caption)
                                                        .monospacedDigit()
                                                        .foregroundColor(AppColors.secondaryText)
                                                }
                                                Spacer()
                                                VStack(alignment: .trailing, spacing: 3) {
                                                    Text("Fee: \(Formatters.currency(fill.fee, isPrivate: false))")
                                                        .font(AppTypography.caption)
                                                        .monospacedDigit()
                                                        .foregroundColor(AppColors.secondaryText)
                                                    Text(Formatters.dateOnly(fill.executedAt, timeZone: env.currentTimeZone))
                                                        .font(AppTypography.caption)
                                                        .monospacedDigit()
                                                        .foregroundColor(AppColors.secondaryText)
                                                }
                                            }
                                            .padding(.vertical, 2)
                                            
                                            if fill.id != preview.usableExecutions.prefix(3).last?.id {
                                                Divider().background(AppColors.border.opacity(0.3))
                                            }
                                        }
                                    }
                                }
                                
                                // Confirm Button
                                AppPrimaryButton("Confirm Import \(preview.usableExecutions.count) Fills", icon: "arrow.up.circle.fill") {
                                    commitImport(preview.usableExecutions)
                                }
                            }
                        }
                    }
                }
                .padding(16)
            }
            .fileImporter(
                isPresented: $isFileImporterPresented,
                allowedContentTypes: [.commaSeparatedText, .plainText],
                allowsMultipleSelection: false
            ) { result in
                switch result {
                case .success(let urls):
                    guard let url = urls.first else { return }
                    loadFile(at: url)
                case .failure(let error):
                    AppLogger.error("Failed to pick file", error: error)
                    importError = "The file could not be picked: \(error.localizedDescription)"
                }
            }
        }
        .background(AppColors.background)
        .onDisappear {
            parsingTask?.cancel()
        }
        .onChange(of: dataStore.selectedAccountId) { _, _ in
            // A preview is stamped with the account selected at parse time: never commit it to another account.
            isImportSuccess = false
            if !csvContent.isEmpty, importedFileName != nil {
                generatePreview(csvContent)
            } else {
                previewResult = nil
                previewAccountId = nil
            }
        }
    }
    
    private func loadFile(at url: URL) {
        guard url.startAccessingSecurityScopedResource() else {
            importError = "The file could not be opened. Choose it again from the Files app."
            return
        }
        importError = nil
        parsingTask?.cancel()
        isParsing = true
        // Reading a large statement and parsing it run off the main thread so the screen stays responsive.
        parsingTask = Task.detached(priority: .userInitiated) {
            let outcome: Result<(name: String, text: String), Error> = Result {
                let text = try String(contentsOf: url, encoding: .utf8)
                return (url.lastPathComponent, text)
            }
            url.stopAccessingSecurityScopedResource()
            await MainActor.run {
                guard !Task.isCancelled else { return }
                isParsing = false
                switch outcome {
                case .success(let file):
                    importedFileName = file.name
                    csvContent = file.text
                    generatePreview(file.text)
                case .failure(let error):
                    AppLogger.error("Failed to read file", error: error)
                    importedFileName = nil
                    csvContent = ""
                    previewResult = nil
                    previewAccountId = nil
                    importError = "The file could not be read as text. Export the statement as a UTF-8 CSV and try again."
                }
            }
        }
    }
    
    private func generatePreview(_ content: String) {
        isImportSuccess = false
        // Timestamps without an explicit offset are interpreted in the configured import timezone so
        // that the content hash (and therefore the duplicate detection) does not depend on the device
        // timezone. The device timezone is still checked to catch statements imported by older builds.
        let importTimeZone = TimeZone(identifier: dataStore.generalSettings.defaultImportTimeZone)
            ?? env.currentTimeZone
        let accountId = dataStore.selectedAccountId
        guard !dataStore.isSyncedAccount(accountId) else {
            previewResult = nil
            previewAccountId = nil
            isParsing = false
            return
        }
        previewAccountId = accountId
        // The previous preview is cleared first: it belongs to the previously selected account and
        // must not stay confirmable while the new one is still being parsed.
        previewResult = nil
        let legacyTimeZone = env.currentTimeZone
        let existingHashes = dataStore.existingHashesForSelectedAccount
        parsingTask?.cancel()
        isParsing = true
        parsingTask = Task.detached(priority: .userInitiated) {
            let preview = StandardCSVImporter.preview(
                csvText: content,
                accountId: accountId,
                existingHashes: existingHashes,
                timeZone: importTimeZone,
                legacyTimeZone: legacyTimeZone
            )
            await MainActor.run {
                guard !Task.isCancelled else { return }
                previewResult = preview
                isParsing = false
            }
        }
    }
    
    private func commitImport(_ usable: [Execution]) {
        guard let accountId = previewAccountId,
              accountId == dataStore.selectedAccountId,
              !dataStore.isSyncedAccount(accountId) else {
            previewResult = nil
            previewAccountId = nil
            if !csvContent.isEmpty { generatePreview(csvContent) }
            return
        }
        dataStore.importExecutions(accountId: accountId, newExecutions: usable)
        successCount = usable.count
        isImportSuccess = true
        previewResult = nil
        previewAccountId = nil
        importedFileName = nil
    }
}
