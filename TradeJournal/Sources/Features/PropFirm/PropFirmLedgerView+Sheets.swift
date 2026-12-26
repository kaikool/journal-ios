import SwiftUI

// MARK: - New Prop Account Sheet

public struct NewPropAccountSheet: View {
    @Environment(\.dismiss) private var dismiss
    let defaultCurrency: String
    var initialFirm: String = "Topstep"
    var initialProgram: PropProgram = .evaluation
    var initialSizeText: String = ""
    var parentId: String? = nil
    
    @State private var firm: String
    @State private var name: String = ""
    @State private var program: PropProgram
    @State private var sizeText: String
    @State private var notes: String = ""
    @State private var sizeError: String? = nil
    
    var onSave: (PropAccountItem) -> Void
    
    public init(
        defaultCurrency: String,
        initialFirm: String = "Topstep",
        initialProgram: PropProgram = .evaluation,
        initialSizeText: String = "",
        parentId: String? = nil,
        onSave: @escaping (PropAccountItem) -> Void
    ) {
        self.defaultCurrency = defaultCurrency
        self.initialFirm = initialFirm
        self.initialProgram = initialProgram
        self.initialSizeText = initialSizeText
        self.parentId = parentId
        self.onSave = onSave
        _firm = State(initialValue: initialFirm)
        _program = State(initialValue: initialProgram)
        _sizeText = State(initialValue: initialSizeText)
    }
    
    public var body: some View {
        NavigationStack {
            Form {
                if let pId = parentId {
                    Section("Lineage Link") {
                        HStack {
                            Image(systemName: "link")
                                .foregroundColor(AppColors.accent)
                            Text("Next phase (Parent: \(pId))")
                                .font(AppTypography.captionBold)
                                .foregroundColor(AppColors.accent)
                        }
                    }
                }
                
                Section("Firm & Account Name") {
                    AppTextField("Firm name (Topstep, FTMO, Apex...)", text: $firm)
                    AppTextField("Account name", text: $name)
                }
                
                Section("Program Type & Size") {
                    AppDropdownField(
                        label: "Stage",
                        selection: $program,
                        options: PropProgram.allCases,
                        titleFor: { $0.label }
                    )
                    AppNumericField(text: $sizeText, placeholder: "Account size (\(defaultCurrency))")
                        .keyboardType(.numberPad)
                    if let sizeError = sizeError {
                        Text(sizeError)
                            .font(AppTypography.caption)
                            .foregroundColor(AppColors.loss)
                    }
                }
                
                Section("Notes") {
                    AppTextField("Drawdown rules, profit targets...", text: $notes)
                }
            }
            .font(AppTypography.inputText)
            .navigationTitle(parentId == nil ? "Track account" : "Next stage / Phase")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    ModalSecondaryButton("Cancel") { dismiss() }
                }.withoutSharedGlass()
                ToolbarItem(placement: .confirmationAction) {
                    ModalPrimaryButton("Save") {
                        let today = Formatters.isoDayString(from: Date())
                        // A malformed size must be corrected, never silently stored as a zero-sized account.
                        let trimmedSize = sizeText.trimmingCharacters(in: .whitespaces)
                        let sizeValue: Int64
                        if trimmedSize.isEmpty {
                            sizeValue = 0
                        } else if let parsed = Int64(trimmedSize), parsed >= 0 {
                            sizeValue = parsed
                        } else {
                            sizeError = "Enter a whole-number account size."
                            return
                        }
                        sizeError = nil
                        let sizeMinor = sizeValue * 100
                        
                        let acc = PropAccountItem(
                            firm: firm,
                            name: name.isEmpty ? "\(firm) Account" : name,
                            program: program,
                            status: .active,
                            currency: defaultCurrency,
                            sizeMinor: sizeMinor,
                            parentId: parentId,
                            openedOn: today,
                            notes: notes
                        )
                        onSave(acc)
                        dismiss()
                    }
                }.withoutSharedGlass()
            }
        }
    }
}

// MARK: - Edit Prop Account Sheet

public struct EditPropAccountSheet: View {
    @Environment(\.dismiss) private var dismiss
    let account: PropAccountItem
    var onSave: (PropAccountItem) -> Void
    
    @State private var name: String
    @State private var status: PropStatus
    @State private var notes: String
    @State private var renewalDateText: String
    @State private var renewalAmountText: String
    @State private var closedDateText: String
    @State private var showDeleteConfirm: Bool = false
    @State private var formError: String? = nil
    
    public init(account: PropAccountItem, onSave: @escaping (PropAccountItem) -> Void) {
        self.account = account
        self.onSave = onSave
        self._name = State(initialValue: account.name)
        self._status = State(initialValue: account.status)
        self._notes = State(initialValue: account.notes)
        self._renewalDateText = State(initialValue: account.renewalOn ?? "")
        // Keep the cents of an existing renewal fee: the old integer division dropped them on every edit.
        self._renewalAmountText = State(initialValue: account.renewalMinor.map { String(describing: Decimal($0) / 100) } ?? "")
        _closedDateText = State(initialValue: account.closedOn ?? "")
    }
    
    public var body: some View {
        NavigationStack {
            Form {
                Section("Firm & Account Name") {
                    Text("Firm: \(account.firm)")
                        .foregroundColor(AppColors.secondaryText)
                    AppTextField("Account name", text: $name)
                }
                
                Section("Status") {
                    AppDropdownField(
                        label: "Account Status",
                        selection: $status,
                        options: PropStatus.allCases,
                        titleFor: { $0.label }
                    )
                    if status == .passed || status == .breached || status == .closed {
                        AppTextField("Closed date (YYYY-MM-DD)", text: $closedDateText)
                    }
                }
                
                Section("Renewal Reminder") {
                    AppTextField("Next renewal date (YYYY-MM-DD)", text: $renewalDateText)
                    AppNumericField(text: $renewalAmountText, placeholder: "Renewal fee (\(account.currency))")
                        .keyboardType(.numberPad)
                }
                
                Section("Notes") {
                    AppTextField("Account notes...", text: $notes)
                    if let formError = formError {
                        Text(formError)
                            .font(AppTypography.caption)
                            .foregroundColor(AppColors.loss)
                    }
                }
                
                Section {
                    AppDestructiveButton("Delete Prop Account", icon: "trash") {
                        showDeleteConfirm = true
                    }
                }
            }
            .font(AppTypography.inputText)
            .navigationTitle("Edit account")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    ModalSecondaryButton("Cancel") { dismiss() }
                }.withoutSharedGlass()
                ToolbarItem(placement: .confirmationAction) {
                    ModalPrimaryButton("Save") {
                        var updated = account
                        let cleanName = name.trimmingCharacters(in: .whitespaces)
                        updated.name = cleanName.isEmpty ? account.name : cleanName
                        updated.status = status
                        updated.notes = notes
                        let cleanClosed = closedDateText.trimmingCharacters(in: .whitespaces)
                        let cleanRenewal = renewalDateText.trimmingCharacters(in: .whitespaces)
                        // Hand-typed dates are rejected here instead of flowing into reminders as malformed keys.
                        if !cleanClosed.isEmpty, !isValidIsoDay(cleanClosed) {
                            formError = "Closed date must be a real date written as YYYY-MM-DD."
                            return
                        }
                        if !cleanRenewal.isEmpty, !isValidIsoDay(cleanRenewal) {
                            formError = "Next renewal date must be a real date written as YYYY-MM-DD."
                            return
                        }
                        updated.closedOn = cleanClosed.isEmpty ? nil : cleanClosed
                        updated.renewalOn = cleanRenewal.isEmpty ? nil : cleanRenewal
                        
                        // A decimal fee such as 49.99 parses through the engine; it is no longer dropped.
                        let cleanRenewalAmount = renewalAmountText.trimmingCharacters(in: .whitespaces)
                        if cleanRenewalAmount.isEmpty {
                            updated.renewalMinor = nil
                        } else if let renewalMinor = try? PropFirmEngine.toMinor(value: cleanRenewalAmount, currency: account.currency) {
                            updated.renewalMinor = renewalMinor
                        } else {
                            formError = "Renewal fee must be a non-negative amount, e.g. 49.99."
                            return
                        }
                        formError = nil
                        updated.revision += 1
                        updated.updatedAt = JournalIds.nowIso()
                        onSave(updated)
                        dismiss()
                    }
                }.withoutSharedGlass()
            }
            .appConfirmationAlert(
                isPresented: $showDeleteConfirm,
                title: "Delete “\(account.name)”? ",
                message: "This will permanently remove this prop account and all its transactions from your device and Supabase.",
                confirmTitle: "Delete permanently"
            ) {
                TradeDataStore.shared.deletePropAccount(id: account.id)
                dismiss()
            }
        }
    }
}

// MARK: - Prop Audit Trail Sheet

public struct PropAuditTrailSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var dataStore: TradeDataStore
    let audits: [PropAuditItem]
    
    public init(audits: [PropAuditItem]) {
        self.audits = audits
    }
    
    public var body: some View {
        NavigationStack {
            List {
                if audits.isEmpty {
                    AppEmptyState(
                        icon: "clock.arrow.circlepath",
                        title: "No audit history recorded",
                        message: "Changes to prop firm accounts, payouts, and expenses will be logged here automatically.",
                        iconColor: AppColors.secondaryText,
                        isInCard: true
                    )
                    .listRowBackground(Color.clear)
                } else {
                    ForEach(audits.reversed()) { a in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text(a.entityType.uppercased())
                                    .font(AppTypography.badgeStandard)
                                    .foregroundColor(AppColors.accent)
                                Spacer()
                                Text(a.createdAt.prefix(19))
                                    .font(AppTypography.captionMicro)
                                    .foregroundColor(AppColors.secondaryText)
                            }
                            Text(a.reason)
                                .font(AppTypography.captionBold)
                                .foregroundColor(AppColors.primaryText)
                            
                            let entityName: String = {
                                if let acc = dataStore.propAccounts.first(where: { $0.id == a.entityId }) {
                                    return Formatters.cleanAccountName(acc.name)
                                }
                                if let acc = dataStore.accounts.first(where: { $0.id == a.entityId }) {
                                    return Formatters.cleanAccountName(acc.name)
                                }
                                return Formatters.formatEntityId(a.entityId)
                            }()
                            Text("Target: \(entityName)")
                                .font(AppTypography.captionMicro)
                                .foregroundColor(AppColors.secondaryText)
                        }
                        .padding(.vertical, 4)
                    }
                }
            }
            .navigationTitle("Prop Audit Trail")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    ModalPrimaryButton("Done") { dismiss() }
                }.withoutSharedGlass()
            }
        }
    }
}

// MARK: - New Prop Entry Sheet

public struct NewPropEntrySheet: View {
    @Environment(\.dismiss) private var dismiss
    let accounts: [PropAccountItem]
    let defaultCurrency: String
    
    @State private var selectedAccountId: String = ""
    @State private var firm: String = "Topstep"
    @State private var kind: String = "expense"
    @State private var category: PropExpenseCategory = .evaluation
    @State private var amountText: String = ""
    @State private var splitText: String = "90"
    @State private var feeText: String = "0"
    @State private var notes: String = ""
    @State private var amountError: String? = nil
    
    var onSave: (PropEntryItem) -> Void
    
    public init(accounts: [PropAccountItem], defaultCurrency: String, onSave: @escaping (PropEntryItem) -> Void) {
        self.accounts = accounts
        self.defaultCurrency = defaultCurrency
        self.onSave = onSave
    }
    
    public var body: some View {
        NavigationStack {
            Form {
                Section("Linked Account") {
                    let accountOptions = [""] + accounts.map { $0.id }
                    AppDropdownField(
                        label: "Account",
                        selection: $selectedAccountId,
                        options: accountOptions,
                        titleFor: { id in
                            if id.isEmpty { return "Shared firm cost" }
                            if let a = accounts.first(where: { $0.id == id }) {
                                return "\(a.firm) - \(a.name)"
                            }
                            return id
                        }
                    )
                }
                
                Section("Classification") {
                    AppDropdownField(
                        label: "Transaction Type",
                        selection: $kind,
                        options: ["expense", "payout"],
                        titleFor: { $0 == "expense" ? "Expense (Fee, reset...)" : "Payout request" }
                    )
                    
                    if kind == "expense" {
                        AppDropdownField(
                            label: "Expense Category",
                            selection: $category,
                            options: PropExpenseCategory.allCases,
                            titleFor: { $0.label }
                        )
                    }
                }
                
                Section("Amount") {
                    AppNumericField(text: $amountText, placeholder: "Amount (\(defaultCurrency))")
                    
                    if kind == "payout" {
                        AppNumericField(text: $splitText, placeholder: "Trader split (%) (e.g. 90)")
                            .keyboardType(.numberPad)
                        AppNumericField(text: $feeText, placeholder: "Transfer fee (\(defaultCurrency))")
                    }
                    
                    if let amountError = amountError {
                        Text(amountError)
                            .font(AppTypography.caption)
                            .foregroundColor(AppColors.loss)
                    }
                }
                
                Section("Notes") {
                    AppTextField("Invoice number, context...", text: $notes)
                }
            }
            .font(AppTypography.inputText)
            .navigationTitle("Record expense / Payout")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    ModalSecondaryButton("Cancel") { dismiss() }
                }.withoutSharedGlass()
                ToolbarItem(placement: .confirmationAction) {
                    ModalPrimaryButton("Save", isEnabled: !amountText.trimmingCharacters(in: .whitespaces).isEmpty) {
                        let today = Formatters.isoDayString(from: Date())
                        // The engine's validation message is shown instead of storing a zero amount.
                        let minor: Int64
                        let feeMinor: Int64
                        let splitBps: Int
                        do {
                            minor = try PropFirmEngine.toMinor(value: amountText, currency: defaultCurrency)
                            let trimmedFee = feeText.trimmingCharacters(in: .whitespaces)
                            if trimmedFee.isEmpty {
                                feeMinor = 0
                            } else {
                                feeMinor = try PropFirmEngine.toMinor(value: trimmedFee, currency: defaultCurrency)
                            }
                            let trimmedSplit = splitText.trimmingCharacters(in: .whitespaces)
                            if trimmedSplit.isEmpty {
                                splitBps = 10000
                            } else if let split = Int(trimmedSplit), (0...100).contains(split) {
                                splitBps = split * 100
                            } else {
                                throw PropFirmError.validation("Trader split must be a whole percentage from 0 to 100.")
                            }
                        } catch {
                            amountError = error.localizedDescription
                            return
                        }
                        amountError = nil
                        
                        let linkedAcc = accounts.first(where: { $0.id == selectedAccountId })
                        let firmName = linkedAcc?.firm ?? firm
                        
                        let entry = PropEntryItem(
                            accountId: selectedAccountId.isEmpty ? nil : selectedAccountId,
                            firm: firmName,
                            kind: kind,
                            category: kind == "payout" ? "payout" : category.rawValue,
                            currency: defaultCurrency,
                            amountMinor: minor,
                            splitBps: splitBps,
                            feeMinor: feeMinor,
                            occurredOn: today,
                            status: kind == "payout" ? .requested : .completed,
                            notes: notes
                        )
                        onSave(entry)
                        dismiss()
                    }
                }.withoutSharedGlass()
            }
        }
    }
}

// MARK: - Add Receipt Sheet

public struct AddReceiptSheet: View {
    @Environment(\.dismiss) private var dismiss
    let payout: PropEntryItem
    
    @State private var amountText: String = ""
    @State private var isReversal: Bool = false
    @State private var reference: String = ""
    @State private var notes: String = ""
    @State private var amountError: String? = nil
    
    var onAdd: (PropReceiptItem) -> Void
    
    public init(payout: PropEntryItem, onAdd: @escaping (PropReceiptItem) -> Void) {
        self.payout = payout
        self.onAdd = onAdd
    }
    
    public var body: some View {
        NavigationStack {
            Form {
                Section("Payout Details") {
                    Text("Firm: \(payout.firm)")
                    Text("Expected payout: \(Formatters.formatCurrency(Decimal(PropFirmEngine.expectedPayout(entry: payout)) / 100, currency: payout.currency))")
                }
                
                Section("Cash Settlement") {
                    AppToggleRow("Reversal / Return?", isOn: $isReversal)
                    AppNumericField(text: $amountText, placeholder: "Actual amount received (\(payout.currency))")
                    AppTextField("Bank reference (Deel, Wise...)", text: $reference)
                    
                    if let amountError = amountError {
                        Text(amountError)
                            .font(AppTypography.caption)
                            .foregroundColor(AppColors.loss)
                    }
                }
                
                Section("Notes") {
                    AppTextField("Additional notes...", text: $notes)
                }
            }
            .navigationTitle("Record payout receipt")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    ModalSecondaryButton("Cancel") { dismiss() }
                }.withoutSharedGlass()
                ToolbarItem(placement: .confirmationAction) {
                    ModalPrimaryButton("Confirm", isEnabled: !amountText.trimmingCharacters(in: .whitespaces).isEmpty) {
                        let today = Formatters.isoDayString(from: Date())
                        let minor: Int64
                        do {
                            minor = try PropFirmEngine.toMinor(value: amountText, currency: payout.currency)
                        } catch {
                            amountError = error.localizedDescription
                            return
                        }
                        amountError = nil
                        
                        let rcpt = PropReceiptItem(
                            payoutId: payout.id,
                            kind: isReversal ? "reversal" : "receipt",
                            amountMinor: minor,
                            occurredOn: today,
                            reference: reference,
                            notes: notes
                        )
                        onAdd(rcpt)
                        dismiss()
                    }
                }.withoutSharedGlass()
            }
        }
    }
}

// MARK: - Add Refund Sheet

public struct AddRefundSheet: View {
    @Environment(\.dismiss) private var dismiss
    let expense: PropEntryItem
    
    @State private var amountText: String = ""
    @State private var notes: String = "Evaluation fee refund after passing"
    @State private var amountError: String? = nil
    
    var onRefund: (PropEntryItem) -> Void
    
    public init(expense: PropEntryItem, onRefund: @escaping (PropEntryItem) -> Void) {
        self.expense = expense
        self.onRefund = onRefund
    }
    
    public var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text("In prop trading, evaluation or challenge fees are often reimbursed by the firm upon passing and reaching the first payout. Recording a fee refund reduces your net spend.")
                        .font(AppTypography.caption)
                        .foregroundColor(AppColors.secondaryText)
                } header: {
                    Text("Fee reimbursement")
                }
                
                Section("Original Expense") {
                    Text("Firm: \(expense.firm)")
                    Text("Amount spent: \(Formatters.formatCurrency(Decimal(expense.amountMinor) / 100, currency: expense.currency))")
                }
                
                Section("Refund Details") {
                    AppNumericField(text: $amountText, placeholder: "Refunded amount (\(expense.currency))")
                    AppTextField("Notes...", text: $notes)
                    
                    if let amountError = amountError {
                        Text(amountError)
                            .font(AppTypography.caption)
                            .foregroundColor(AppColors.loss)
                    }
                }
            }
            .font(AppTypography.inputText)
            .navigationTitle("Record fee refund")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    ModalSecondaryButton("Cancel") { dismiss() }
                }.withoutSharedGlass()
                ToolbarItem(placement: .confirmationAction) {
                    ModalPrimaryButton("Save", isEnabled: !amountText.trimmingCharacters(in: .whitespaces).isEmpty) {
                        let today = Formatters.isoDayString(from: Date())
                        let minor: Int64
                        do {
                            minor = try PropFirmEngine.toMinor(value: amountText, currency: expense.currency)
                        } catch {
                            amountError = error.localizedDescription
                            return
                        }
                        amountError = nil
                        
                        let refundEntry = PropEntryItem(
                            accountId: expense.accountId,
                            firm: expense.firm,
                            kind: "refund",
                            category: "refund",
                            currency: expense.currency,
                            amountMinor: minor,
                            occurredOn: today,
                            status: .completed,
                            parentId: expense.id,
                            notes: notes
                        )
                        onRefund(refundEntry)
                        dismiss()
                    }
                }.withoutSharedGlass()
            }
        }
    }
}

// MARK: - Prop CSV Import Sheet

public struct PropCsvImportSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var dataStore = TradeDataStore.shared
    
    @State private var csvContent: String = ""
    @State private var importResult: PropCsvImportResult? = nil
    @State private var errorMessage: String? = nil
    @State private var isImporting: Bool = false
    
    public init() {}
    
    public var body: some View {
        NavigationStack {
            Form {
                Section("Standard CSV Template (/prop-cash-template.csv)") {
                    Text("id,kind,firm,account_id,currency,date,amount,category,expense_id,reference,notes")
                        .font(AppTypography.codeBlock)
                        .foregroundColor(AppColors.secondaryText)
                }
                
                Section("CSV Content") {
                    TextEditor(text: $csvContent)
                        .frame(minHeight: 160)
                        .font(AppTypography.codeBlock)
                    
                    if let err = errorMessage {
                        Text(err)
                            .font(AppTypography.caption)
                            .foregroundColor(AppColors.loss)
                    }
                }
                
                if let res = importResult {
                    Section("Import Preview") {
                        Text("Valid rows to import: \(res.imported)")
                            .foregroundColor(AppColors.profit)
                        Text("Duplicate rows skipped: \(res.skipped)")
                            .foregroundColor(AppColors.secondaryText)
                    }
                }
            }
            .navigationTitle("Import Prop CSV")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    ModalSecondaryButton("Close") { dismiss() }
                }.withoutSharedGlass()
                ToolbarItem(placement: .confirmationAction) {
                    if importResult == nil {
                        ModalPrimaryButton("Preview", isEnabled: !csvContent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) {
                            do {
                                errorMessage = nil
                                let res = try dataStore.importPropCsvData(csvText: csvContent, preview: true)
                                importResult = res
                            } catch {
                                errorMessage = error.localizedDescription
                            }
                        }
                    } else {
                        ModalPrimaryButton("Import") {
                            do {
                                errorMessage = nil
                                _ = try dataStore.importPropCsvData(csvText: csvContent, preview: false)
                                dismiss()
                            } catch {
                                errorMessage = error.localizedDescription
                            }
                        }
                    }
                }.withoutSharedGlass()
            }
        }
    }
}

/// Strict `YYYY-MM-DD` day-key check for the hand-typed date fields in the prop firm sheets:
/// the shape must match and the parsed day must round-trip back to the same key.
private func isValidIsoDay(_ text: String) -> Bool {
    guard text.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil,
          let parsed = Formatters.date(fromIsoDay: text) else {
        return false
    }
    return Formatters.isoDayString(from: parsed) == text
}
