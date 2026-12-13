import Foundation

public enum LLMModelCatalog {
    /// Current OpenAI chat-completions models (Dec 2026). `gpt-4.1-mini` kept as a non-reasoning fallback.
    public static let openAIModels = ["gpt-5.4-mini", "gpt-5-mini", "gpt-5.5", "gpt-4.1-mini"]
    /// Current Claude models (Dec 2026): Haiku 5.5 (fast/cheap), Sonnet 5.5 (balanced), Opus 5.5 (most capable).
    public static let claudeModels = ["claude-haiku-5-5", "claude-sonnet-5-5", "claude-opus-5-5"]
    public static let onDeviceModelID = "apple-intelligence"
    public static let onDeviceModels = [onDeviceModelID]

    public static func models(for provider: LLMProvider) -> [String] {
        switch provider {
        case .onDevice:
            return onDeviceModels
        case .openAI:
            return openAIModels
        case .claude:
            return claudeModels
        }
    }

    public static func contains(_ model: String, provider: LLMProvider) -> Bool {
        models(for: provider).contains(model)
    }

    public static func defaults(for provider: LLMProvider) -> (defaultModel: String, initialPassModel: String, proModel: String) {
        switch provider {
        case .onDevice:
            return (onDeviceModelID, onDeviceModelID, onDeviceModelID)
        case .openAI:
            return ("gpt-5.4-mini", "gpt-5.4-mini", "gpt-5.5")
        case .claude:
            return ("claude-sonnet-5-5", "claude-haiku-5-5", "claude-opus-5-5")
        }
    }

    /// Maps retired model ids saved by older builds onto their current replacement.
    public static func canonicalModel(_ model: String, provider: LLMProvider) -> String {
        switch provider {
        case .onDevice:
            return model
        case .openAI:
            switch model {
            case "gpt-4o-mini", "gpt-4.1-nano":
                return "gpt-5.4-mini"
            case "gpt-4o", "gpt-4.1", "gpt-5":
                return "gpt-5.5"
            default:
                return model
            }
        case .claude:
            if model.hasPrefix("claude-3-5-haiku") || model.hasPrefix("claude-haiku-4") {
                return "claude-haiku-5-5"
            }
            if model.hasPrefix("claude-3-5-sonnet") || model.hasPrefix("claude-3-7-sonnet") || model.hasPrefix("claude-sonnet-4") || model == "claude-sonnet-5" {
                return "claude-sonnet-5-5"
            }
            if model.hasPrefix("claude-opus-4") || model == "claude-opus-5" {
                return "claude-opus-5-5"
            }
            return model
        }
    }

    /// OpenAI reasoning models reject `temperature` and spend part of the completion budget on reasoning.
    public static func isOpenAIReasoningModel(_ model: String) -> Bool {
        model.hasPrefix("gpt-5") || model.hasPrefix("o1") || model.hasPrefix("o3") || model.hasPrefix("o4")
    }

    public static func displayName(for model: String, provider: LLMProvider) -> String {
        if provider == .onDevice, model == onDeviceModelID {
            return "Apple Intelligence"
        }
        return model
    }
}
