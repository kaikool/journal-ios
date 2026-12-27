import Foundation

// MARK: - Pre-Trade Multi-Timeframe Analysis Request (3-Model Consensus Ensemble)
extension AIReflectionService {

    // MARK: - Unified Multi-Model Parallel Ensemble Execution & Synthesis
    func resolveEnsembleApiKeys(from config: AiSettingsConfig) -> (groq: String, gemini: String) {
        let groqKey = config.groqKey.trimmingCharacters(in: .whitespaces).isEmpty ? AiSettingsConfig.defaultGroqKey : config.groqKey.trimmingCharacters(in: .whitespaces)
        let groqBackupKey = config.groqBackupKey.trimmingCharacters(in: .whitespaces).isEmpty ? AiSettingsConfig.defaultGroqBackupKey : config.groqBackupKey.trimmingCharacters(in: .whitespaces)
        let geminiKey = config.geminiKey.trimmingCharacters(in: .whitespaces).isEmpty ? AiSettingsConfig.defaultGeminiKey : config.geminiKey.trimmingCharacters(in: .whitespaces)
        let effectiveGroqKey = !groqKey.isEmpty ? groqKey : groqBackupKey
        return (effectiveGroqKey, geminiKey)
    }

    func runParallelEnsembleWorkers(
        groqKey: String,
        geminiKey: String,
        prompt: String,
        metrics: TradeMetrics?,
        language: String,
        traderProfile: TraderProfileConfig?,
        sessionSummary: AIAccountSessionSummary?,
        conversationHistory: [AICoachMessage]?,
        specialize: Bool = false
    ) async -> [(String, String)] {
        guard (!groqKey.isEmpty || !geminiKey.isEmpty), !Task.isCancelled else { return [] }
        async let worker1 = self.callModelSafe(
            endpoint: Self.groqEndpoint,
            apiKey: groqKey,
            model: ForecastLab.models[0],
            action: .critique,
            prompt: prompt + (specialize ? "\nIndependent role: Audit D1/H4 trend and opposing structure. Still return the requested JSON." : ""),
            metrics: metrics,
            language: language,
            traderProfile: traderProfile,
            sessionSummary: sessionSummary,
            conversationHistory: conversationHistory
        )
        async let worker2 = self.callModelSafe(
            endpoint: Self.groqEndpoint,
            apiKey: groqKey,
            model: ForecastLab.models[1],
            action: .critique,
            prompt: prompt + (specialize ? "\nIndependent role: Check execution timing, momentum and entry invalidation on closed H1/M15 candles. Still return the requested JSON." : ""),
            metrics: metrics,
            language: language,
            traderProfile: traderProfile,
            sessionSummary: sessionSummary,
            conversationHistory: conversationHistory
        )
        async let worker3 = self.callModelSafe(
            endpoint: Self.geminiEndpoint,
            apiKey: geminiKey,
            model: ForecastLab.models[2],
            action: .critique,
            prompt: prompt + (specialize ? "\nIndependent role: Challenge the setup. Test the strongest opposing case and identify missing evidence. Still return the requested JSON." : ""),
            metrics: metrics,
            language: language,
            traderProfile: traderProfile,
            sessionSummary: sessionSummary,
            conversationHistory: conversationHistory
        )
        let (res1, res2, res3) = await (worker1, worker2, worker3)
        return zip(ForecastLab.models, [res1, res2, res3]).compactMap { model, reply in
            guard let text = reply, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return (model, text)
        }
    }

    func runEnsembleSynthesizer(
        synthesisPrompt: String,
        validAnalyses: [String],
        groqKey: String,
        geminiKey: String,
        metrics: TradeMetrics?,
        language: String,
        traderProfile: TraderProfileConfig?,
        sessionSummary: AIAccountSessionSummary?,
        conversationHistory: [AICoachMessage]?
    ) async -> String? {
        // VÒNG 2: Chief Risk Officer Synthesizer (Qwen-27B on Groq, fallback to GPT-120B then Gemini)
        do {
            return try await callOpenAiCompatible(
                endpoint: Self.groqEndpoint,
                apiKey: groqKey,
                model: "qwen/qwen3.8-27b",
                action: .critique,
                prompt: synthesisPrompt,
                metrics: metrics,
                edgeScore: nil,
                language: language,
                traderProfile: traderProfile,
                chartImageBase64: nil,
                chartImagesBase64: nil,
                sessionSummary: sessionSummary,
                conversationHistory: conversationHistory
            )
        } catch {
            AppLogger.warning("Qwen ensemble synthesis failed: \(error.localizedDescription). Falling back to GPT-120B...")
            do {
                return try await callOpenAiCompatible(
                    endpoint: Self.groqEndpoint,
                    apiKey: groqKey,
                    model: "openai/gpt-oss-120b",
                    action: .critique,
                    prompt: synthesisPrompt,
                    metrics: metrics,
                    edgeScore: nil,
                    language: language,
                    traderProfile: traderProfile,
                    chartImageBase64: nil,
                    chartImagesBase64: nil,
                    sessionSummary: sessionSummary,
                    conversationHistory: conversationHistory
                )
            } catch {
                AppLogger.warning("Groq ensemble synthesis failed: \(error.localizedDescription). Falling back to Gemini synthesis...")
                if !geminiKey.isEmpty {
                    do {
                        return try await callOpenAiCompatible(
                            endpoint: Self.geminiEndpoint,
                            apiKey: geminiKey,
                            model: "gemini-3.5-flash-lite",
                            action: .critique,
                            prompt: synthesisPrompt,
                            metrics: metrics,
                            edgeScore: nil,
                            language: language,
                            traderProfile: traderProfile,
                            chartImageBase64: nil,
                            chartImagesBase64: nil,
                            sessionSummary: sessionSummary,
                            conversationHistory: conversationHistory
                        )
                    } catch {
                        AppLogger.warning("Gemini ensemble synthesis failed: \(error.localizedDescription)")
                    }
                }
            }
        }
        return validAnalyses.first
    }

    func callModelSafe(
        endpoint: String,
        apiKey: String,
        model: String,
        action: AIReflectionAction,
        prompt: String,
        metrics: TradeMetrics?,
        language: String,
        traderProfile: TraderProfileConfig?,
        sessionSummary: AIAccountSessionSummary?,
        conversationHistory: [AICoachMessage]?
    ) async -> String? {
        guard !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !Task.isCancelled else { return nil }
        do {
            return try await callOpenAiCompatible(
                endpoint: endpoint,
                apiKey: apiKey,
                model: model,
                action: action,
                prompt: prompt,
                metrics: metrics,
                edgeScore: nil,
                language: language,
                traderProfile: traderProfile,
                chartImageBase64: nil,
                chartImagesBase64: nil,
                sessionSummary: sessionSummary,
                conversationHistory: conversationHistory
            )
        } catch {
            if isCancellationError(error) { return nil }
            AppLogger.warning("Ensemble worker '\(model)' encountered error: \(error.localizedDescription)")
            return nil
        }
    }

    // MARK: - Dedicated Single Trade AI Coaching
    public func requestTradeCoaching(
        trade: Trade,
        language: String? = nil,
        recentCandlesSummary: String? = nil,
        bars: [MarketBar]? = nil,
        chartImageBase64: String? = nil,
        linkedPreTradePlan: AdvisorCommitmentRecord? = nil
    ) async throws -> String {
        let (config, sessionSummary, metrics, displayTimeZone) = await MainActor.run { () -> (AiSettingsConfig, AIAccountSessionSummary, TradeMetrics, String) in
            let ds = TradeDataStore.shared
            let cfg = ds.aiSettings
            let summary = AIAccountContextProvider.captureContext(targetAccountId: trade.accountId, dataStore: ds)
            let accountTrades = trade.accountId.isEmpty ? ds.trades : ds.trades.filter { TradeDataStore.isSameAccountId($0.accountId, trade.accountId) }
            let m = FinancialMetricsEngine.computeMetrics(trades: accountTrades)
            let tz = ds.generalSettings.displayTimeZone
            return (cfg, summary, m, tz)
        }
        let activeLang = language ?? config.language
        let isVi = activeLang == "vi"

        let prompt = AIPromptBuilder.buildTradeCoachingPrompt(
            trade: trade,
            isVi: isVi,
            recentCandlesSummary: recentCandlesSummary,
            bars: bars,
            sessionSummary: sessionSummary,
            displayTimeZone: displayTimeZone,
            linkedPreTradePlan: linkedPreTradePlan,
            keyLevels: [],
            sessionProfiles: [],
            developingProfiles: [],
            detectedPatterns: []
        ) + "\nSeparate entry decision quality from outcome. For entry use only evidence available before entry. State N/A for missing evidence. Compare the original plan, actual fills and exits. For open positions identify invalidation without rewriting the original plan."
        
        let keys = resolveEnsembleApiKeys(from: config)
        let validAnalyses = await runParallelEnsembleWorkers(
            groqKey: keys.groq,
            geminiKey: keys.gemini,
            prompt: prompt,
            metrics: metrics,
            language: activeLang,
            traderProfile: nil,
            sessionSummary: sessionSummary,
            conversationHistory: nil
        ).map { $0.1 }
        if Task.isCancelled { throw CancellationError() }
        
        if validAnalyses.count >= 2 {
            let synthesisPrompt = AIPromptBuilder.buildCoachingEnsembleSynthesisPrompt(
                trade: trade,
                analyses: validAnalyses,
                isVi: isVi
            )
            if let synthesized = await runEnsembleSynthesizer(
                synthesisPrompt: synthesisPrompt,
                validAnalyses: validAnalyses,
                groqKey: keys.groq,
                geminiKey: keys.gemini,
                metrics: metrics,
                language: activeLang,
                traderProfile: nil,
                sessionSummary: sessionSummary,
                conversationHistory: nil
            ) {
                if Task.isCancelled { throw CancellationError() }
                return synthesized
            }
        } else if let single = validAnalyses.first {
            return single
        }
        
        return try await requestReflection(
            action: .critique,
            prompt: prompt,
            metrics: metrics,
            edgeScore: nil,
            language: activeLang,
            chartImageBase64: chartImageBase64,
            sessionSummary: sessionSummary
        )
    }

    public func requestPreTradeMarketAnalysis(
        symbol: String,
        d1Bars: [MarketBar],
        h4Bars: [MarketBar],
        h1Bars: [MarketBar] = [],
        m15Bars: [MarketBar],
        language: String? = nil,
        chartImageBase64: String? = nil,
        chartImagesBase64: [String]? = nil,
        conversationHistory: [AICoachMessage] = [],
        previousAnalysis: String? = nil
    ) async throws -> String {
        let report = try await forecastReport(
            symbol: symbol, d1Bars: d1Bars, h4Bars: h4Bars, h1Bars: h1Bars, m15Bars: m15Bars,
            language: language, chartImageBase64: chartImageBase64, chartImagesBase64: chartImagesBase64,
            conversationHistory: conversationHistory, previousAnalysis: previousAnalysis, weights: [:]
        )
        return report.text
    }

    func forecastReport(
        symbol: String,
        d1Bars: [MarketBar],
        h4Bars: [MarketBar],
        h1Bars: [MarketBar] = [],
        m15Bars: [MarketBar],
        language: String? = nil,
        chartImageBase64: String? = nil,
        chartImagesBase64: [String]? = nil,
        conversationHistory: [AICoachMessage] = [],
        previousAnalysis: String? = nil,
        weights: [String: Double]
    ) async throws -> (text: String, responses: [(String, String)]) {
        let (config, sessionSummary, metrics, traderProfile, displayTimeZone, events, historicalTrades) = await MainActor.run { () -> (AiSettingsConfig, AIAccountSessionSummary, TradeMetrics, TraderProfileConfig, String, [ForexFactoryEvent], [Trade]) in
            let ds = TradeDataStore.shared
            let cfg = ds.aiSettings
            let summary = AIAccountContextProvider.captureContext(dataStore: ds)
            let m = FinancialMetricsEngine.computeMetrics(trades: ds.filteredTrades)
            let prof = cfg.traderProfile
            let tz = ds.generalSettings.displayTimeZone
            let evs = ForexFactoryService.shared.usdEvents
            let trades = ds.filteredTrades
            return (cfg, summary, m, prof, tz, evs, trades)
        }
        
        let activeLang = language ?? config.language
        let isVi = activeLang == "vi"
        let hasImage = (chartImageBase64?.isEmpty == false) || (chartImagesBase64?.isEmpty == false)
        let timing = [("D1", d1Bars, 86400), ("H4", h4Bars, 14400), ("H1", h1Bars, 3600), ("M15", m15Bars, 900)]
            .compactMap { name, bars, seconds -> String? in
                guard let last = bars.last else { return nil }
                let state = last.date.addingTimeInterval(TimeInterval(seconds)) > Date() ? "FORMING" : "CLOSED"
                return "\(name) \(ISO8601DateFormatter().string(from: last.date)) \(state)"
            }.joined(separator: " | ")
        let analogues = ForecastLab.history(m15Bars, now: Date())
        let evidence = analogues.prompt + "\n" + "Latest bar opens: " + timing + ". Never use forming bars as confirmation. State missing inputs."
        let prompt = AIPromptBuilder.buildPreTradeAnalysisPrompt(
            symbol: symbol,
            d1Bars: d1Bars,
            h4Bars: h4Bars,
            h1Bars: h1Bars,
            m15Bars: m15Bars,
            events: events,
            language: activeLang,
            sessionSummary: sessionSummary,
            traderProfile: traderProfile,
            displayTimeZone: displayTimeZone,
            previousAnalysis: previousAnalysis,
            hasImage: hasImage,
            historicalTrades: historicalTrades
        ) + "\n" + evidence
        
        let keys = resolveEnsembleApiKeys(from: config)
        let responses = await runParallelEnsembleWorkers(
            groqKey: keys.groq,
            geminiKey: keys.gemini,
            prompt: prompt,
            metrics: metrics,
            language: activeLang,
            traderProfile: traderProfile,
            sessionSummary: sessionSummary,
            conversationHistory: conversationHistory,
            specialize: true
        )
        let usable = responses.filter { ForecastLab.Signal.parse($0.1) != nil }
        let support = ForecastLab.support(usable, weights: weights)
        let validAnalyses = usable.map { model, body in
            let weight = String(format: "%.2f", weights[model] ?? 1)
            return "Prior performance weight \(weight)x. Evidence takes precedence.\n" + body
        }
        if Task.isCancelled { throw CancellationError() }
        
        if validAnalyses.count >= 2 {
            let currentPriceStr = (m15Bars.last ?? h1Bars.last ?? h4Bars.last ?? d1Bars.last).map { Formatters.rawPrice($0.close) } ?? "Market Price"
            let balStr = sessionSummary.balance.map { Formatters.formatCurrency($0, currency: sessionSummary.accountCurrency) } ?? "N/A"
            let riskNum = traderProfile.numericRiskPercent
            let targetRiskDollars: Decimal = {
                if let bal = sessionSummary.balance, bal > 0 {
                    return bal * (riskNum / 100)
                }
                return 0
            }()
            let targetRiskDollarsStr = targetRiskDollars > 0 ? Formatters.formatCurrency(targetRiskDollars, currency: sessionSummary.accountCurrency) : "N/A"
            
            let d1High = d1Bars.suffix(2).first?.high
            let d1Low = d1Bars.suffix(2).first?.low
            let h4High = h4Bars.suffix(24).map(\.high).max()
            let h4Low = h4Bars.suffix(24).map(\.low).min()
            
            let execBars = !h1Bars.isEmpty ? h1Bars : m15Bars
            let momWin = MomentumEngine.computeWindow(bars: execBars, windowSize: 15)
            let rVal = momWin.currentRSI.map { String(format: "%.1f", ($0 as NSDecimalNumber).doubleValue) } ?? "N/A"
            let eVal = momWin.currentEMA9.map { String(format: "%.1f", ($0 as NSDecimalNumber).doubleValue) } ?? "N/A"
            let wVal = momWin.currentWMA45.map { String(format: "%.1f", ($0 as NSDecimalNumber).doubleValue) } ?? "N/A"
            let alignStr = isVi ? momWin.alignmentVi : momWin.alignmentEn
            let emaWmaStr = isVi ? momWin.emaVsWmaVi : momWin.emaVsWmaEn
            let divStr = isVi ? (momWin.divergenceVi ?? "Không có phân kỳ") : (momWin.divergenceEn ?? "None")
            
            let technicalGroundTruth = isVi ? """
            • D1:  Đỉnh PDH = \(Formatters.price(d1High, symbol: symbol)) | Đáy PDL = \(Formatters.price(d1Low, symbol: symbol))
            • H4:  Biên độ 24 nến: Cao nhất = \(Formatters.price(h4High, symbol: symbol)) | Thấp nhất = \(Formatters.price(h4Low, symbol: symbol))
            • Động lượng 3 đường RSI H1: RSI(14) = \(rVal) | EMA(9) = \(eVal) | WMA(45) = \(wVal)
            • Trạng thái 3 đường RSI: \(alignStr)
            • Nền động lượng (EMA 9 vs WMA 45): \(emaWmaStr)
            • Phân kỳ RSI: \(divStr)
            """ : """
            • D1:  PDH = \(Formatters.price(d1High, symbol: symbol)) | PDL = \(Formatters.price(d1Low, symbol: symbol))
            • H4:  24-Bar Range: High = \(Formatters.price(h4High, symbol: symbol)) | Low = \(Formatters.price(h4Low, symbol: symbol))
            • H1 3-Line RSI Momentum: RSI(14) = \(rVal) | EMA(9) = \(eVal) | WMA(45) = \(wVal)
            • 3-Line RSI Alignment: \(alignStr)
            • Momentum Baseline (EMA 9 vs WMA 45): \(emaWmaStr)
            • RSI Divergence: \(divStr)
            """
            
            let synthesisPrompt = AIPromptBuilder.buildEnsembleSynthesisPrompt(
                symbol: symbol,
                currentPrice: currentPriceStr,
                balance: balStr,
                riskDollars: targetRiskDollarsStr,
                riskPercent: riskNum,
                targetRR: traderProfile.targetRiskRewardRatio,
                analyses: validAnalyses,
                isVi: isVi,
                technicalGroundTruth: technicalGroundTruth + "\n" + evidence + "\n" + support
            )
            
            if let synthesized = await runEnsembleSynthesizer(
                synthesisPrompt: synthesisPrompt,
                validAnalyses: [],
                groqKey: keys.groq,
                geminiKey: keys.gemini,
                metrics: metrics,
                language: activeLang,
                traderProfile: traderProfile,
                sessionSummary: nil,
                conversationHistory: nil
            ) {
                if Task.isCancelled { throw CancellationError() }
                if ForecastLab.Signal.parse(synthesized) != nil {
                    return (synthesized, responses)
                }
                return (ForecastLab.abstain(vi: isVi), responses)
            }
        } else if let single = usable.first {
            return (single.1, responses)
        }
        
        if !responses.isEmpty { return (ForecastLab.abstain(vi: isVi), responses) }
        // Single provider or fallback pipeline
        let fallback = try await requestReflection(
            action: .critique,
            prompt: prompt,
            metrics: metrics,
            edgeScore: nil,
            language: activeLang,
            chartImageBase64: chartImageBase64,
            chartImagesBase64: chartImagesBase64,
            sessionSummary: nil,
            conversationHistory: conversationHistory
        )
        return (ForecastLab.Signal.parse(fallback) == nil ? ForecastLab.abstain(vi: isVi) : fallback, responses)
    }
}
