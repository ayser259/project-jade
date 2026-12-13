import Foundation

public actor LLMProviderRouter {
    public static let shared = LLMProviderRouter()

    public func selectedProvider() async -> LLMProvider {
        let settings = await LLMSettingsStore.shared.currentSettings()
        return settings.provider
    }

    /// False when the master AI switch (Settings → Core Plugins) is off or no key is stored for the selected provider.
    public func hasSelectedProviderAPIKey() async -> Bool {
        guard FeatureFlagsStore.llmEnabledSnapshot else { return false }
        let provider = await selectedProvider()
        switch provider {
        case .openAI:
            return await LLMSettingsStore.shared.hasAPIKey()
        case .claude:
            return await ClaudeAPIKeyStore.shared.hasAPIKey()
        }
    }

    /// True if the selected provider has a key, or any provider has a key (Quick Reply can still run).
    public func hasUsableAPIKeyForQuickReply() async -> Bool {
        guard FeatureFlagsStore.llmEnabledSnapshot else { return false }
        if await hasSelectedProviderAPIKey() { return true }
        let hasOpenAI = await LLMSettingsStore.shared.hasAPIKey()
        let hasClaude = await ClaudeAPIKeyStore.shared.hasAPIKey()
        return hasOpenAI || hasClaude
    }

    /// Which configured model a generic task should use.
    public enum ModelRole: Sendable {
        /// Cheap, high-volume work (summaries, classification).
        case fast
        /// Everyday drafting (replies).
        case standard
        /// Deeper analysis.
        case pro
    }

    /// Runs a structured-output prompt on whichever provider has a key (selected provider first)
    /// and returns the raw JSON text. Throws when AI is switched off, no key exists, or the daily budget is spent.
    public func structuredJSON(
        feature: String,
        systemPrompt: String,
        userPrompt: String,
        role: ModelRole,
        maxTokens: Int,
        schema: LLMSchemaID
    ) async throws -> String {
        guard FeatureFlagsStore.llmEnabledSnapshot else {
            throw LLMProviderRouterError.disabled
        }
        guard await LLMUsageBudget.shared.consume(feature: feature) else {
            throw LLMProviderRouterError.dailyBudgetReached
        }
        let settings = await LLMSettingsStore.shared.currentSettings()
        let selected = settings.provider
        let hasOpenAI = await LLMSettingsStore.shared.hasAPIKey()
        let hasClaude = await ClaudeAPIKeyStore.shared.hasAPIKey()

        let provider: LLMProvider
        switch selected {
        case .openAI:
            if hasOpenAI { provider = .openAI } else if hasClaude { provider = .claude } else {
                throw LLMProviderRouterError.missingAPIKey(provider: selected)
            }
        case .claude:
            if hasClaude { provider = .claude } else if hasOpenAI { provider = .openAI } else {
                throw LLMProviderRouterError.missingAPIKey(provider: selected)
            }
        }

        let model: String
        if provider == selected {
            switch role {
            case .fast: model = settings.initialPassModel
            case .standard: model = settings.defaultModel
            case .pro: model = settings.proModel
            }
        } else {
            let defaults = LLMModelCatalog.defaults(for: provider)
            switch role {
            case .fast: model = defaults.initialPassModel
            case .standard: model = defaults.defaultModel
            case .pro: model = defaults.proModel
            }
        }

        switch provider {
        case .openAI:
            return try await OpenAIService.shared.structuredJSON(
                feature: feature,
                systemPrompt: systemPrompt,
                userPrompt: userPrompt,
                model: model,
                maxTokens: maxTokens,
                schema: schema
            )
        case .claude:
            return try await ClaudeService.shared.structuredJSON(
                feature: feature,
                systemPrompt: systemPrompt,
                userPrompt: userPrompt,
                model: model,
                maxTokens: maxTokens,
                schema: schema
            )
        }
    }

    /// Decodes `structuredJSON` output into a Decodable type.
    public func structured<T: Decodable & Sendable>(
        _ type: T.Type,
        feature: String,
        systemPrompt: String,
        userPrompt: String,
        role: ModelRole,
        maxTokens: Int,
        schema: LLMSchemaID
    ) async throws -> T {
        let raw = try await structuredJSON(
            feature: feature,
            systemPrompt: systemPrompt,
            userPrompt: userPrompt,
            role: role,
            maxTokens: maxTokens,
            schema: schema
        )
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let data = trimmed.data(using: .utf8) else {
            throw LLMProviderRouterError.invalidResponse
        }
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            logError("LLM \(feature) decode failed: \(error)", category: "LLM")
            throw LLMProviderRouterError.invalidResponse
        }
    }

    public func generateDailyBrief(candidates: DailyBriefCandidates) async throws -> DailyBriefLLMResponse {
        guard FeatureFlagsStore.llmEnabledSnapshot else { throw LLMProviderRouterError.disabled }
        guard await LLMUsageBudget.shared.consume(feature: "briefing.generate") else {
            throw LLMProviderRouterError.dailyBudgetReached
        }
        let provider = await selectedProvider()
        switch provider {
        case .openAI:
            return try await OpenAIService.shared.generateDailyBrief(candidates: candidates)
        case .claude:
            return try await ClaudeService.shared.generateDailyBrief(candidates: candidates)
        }
    }

    public func summarizeNewsletterStories(
        subject: String,
        snippet: String,
        sender: String,
        body: String?,
        preferenceContext: String
    ) async throws -> [InsightGenerationResult] {
        guard FeatureFlagsStore.llmEnabledSnapshot else { throw LLMProviderRouterError.disabled }
        guard await LLMUsageBudget.shared.consume(feature: "stories.summarize") else {
            throw LLMProviderRouterError.dailyBudgetReached
        }
        let provider = await selectedProvider()
        switch provider {
        case .openAI:
            return try await OpenAIService.shared.summarizeNewsletterStories(
                subject: subject,
                snippet: snippet,
                sender: sender,
                body: body,
                preferenceContext: preferenceContext
            )
        case .claude:
            return try await ClaudeService.shared.summarizeNewsletterStories(
                subject: subject,
                snippet: snippet,
                sender: sender,
                body: body,
                preferenceContext: preferenceContext
            )
        }
    }

    public func quickReply(
        subject: String,
        sender: String,
        snippet: String,
        body: String,
        userAsk: String,
        currentDraft: String = "",
        recipientsTo: String = "",
        recipientsCc: String = ""
    ) async throws -> String {
        guard FeatureFlagsStore.llmEnabledSnapshot else { throw LLMProviderRouterError.disabled }
        let args = (
            subject: subject,
            sender: sender,
            snippet: snippet,
            body: body,
            userAsk: userAsk,
            currentDraft: currentDraft,
            recipientsTo: recipientsTo,
            recipientsCc: recipientsCc
        )
        let selected = await selectedProvider()
        switch selected {
        case .openAI:
            if await LLMSettingsStore.shared.hasAPIKey() {
                return try await openAIQuickReply(args)
            }
            if await ClaudeAPIKeyStore.shared.hasAPIKey() {
                return try await claudeQuickReply(args)
            }
        case .claude:
            if await ClaudeAPIKeyStore.shared.hasAPIKey() {
                return try await claudeQuickReply(args)
            }
            if await LLMSettingsStore.shared.hasAPIKey() {
                return try await openAIQuickReply(args)
            }
        }
        throw LLMProviderRouterError.missingAPIKey(provider: selected)
    }

    private typealias QuickReplyArgs = (
        subject: String,
        sender: String,
        snippet: String,
        body: String,
        userAsk: String,
        currentDraft: String,
        recipientsTo: String,
        recipientsCc: String
    )

    private func openAIQuickReply(_ args: QuickReplyArgs) async throws -> String {
        try await OpenAIService.shared.quickReply(
            subject: args.subject,
            sender: args.sender,
            snippet: args.snippet,
            body: args.body,
            userAsk: args.userAsk,
            currentDraft: args.currentDraft,
            recipientsTo: args.recipientsTo,
            recipientsCc: args.recipientsCc
        )
    }

    private func claudeQuickReply(_ args: QuickReplyArgs) async throws -> String {
        try await ClaudeService.shared.quickReply(
            subject: args.subject,
            sender: args.sender,
            snippet: args.snippet,
            body: args.body,
            userAsk: args.userAsk,
            currentDraft: args.currentDraft,
            recipientsTo: args.recipientsTo,
            recipientsCc: args.recipientsCc
        )
    }
}

public enum LLMProviderRouterError: LocalizedError, Sendable {
    case missingAPIKey(provider: LLMProvider)
    case disabled
    case dailyBudgetReached
    case invalidResponse

    public var errorDescription: String? {
        switch self {
        case .missingAPIKey(let provider):
            return "Add a \(provider.displayName) API key under Settings → Keys."
        case .disabled:
            return "AI features are turned off under Settings → Core Plugins."
        case .dailyBudgetReached:
            return "Today's AI request limit was reached. It resets tomorrow."
        case .invalidResponse:
            return "The AI response could not be read. Try again."
        }
    }
}
