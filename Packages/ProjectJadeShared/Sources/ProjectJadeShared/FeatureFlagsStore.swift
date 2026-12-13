import Combine
import Foundation

/// User-facing feature toggles for Core Plugins (persisted in `UserDefaults`).
@MainActor
public final class FeatureFlagsStore: ObservableObject {
    public static let shared = FeatureFlagsStore()

    /// Thread-safe reads for actors and background tasks (UserDefaults is thread-safe).
    public nonisolated static func isEnabled(_ key: String, userDefaults: UserDefaults = .standard) -> Bool {
        userDefaults.object(forKey: key) as? Bool ?? true
    }

    public nonisolated static var llmEnabledSnapshot: Bool { isEnabled(Keys.llm) }
    public nonisolated static var storiesEnabledSnapshot: Bool { isEnabled(Keys.stories) }
    public nonisolated static var briefEnabledSnapshot: Bool { isEnabled(Keys.brief) }
    public nonisolated static var quickReplyEnabledSnapshot: Bool { isEnabled(Keys.quickReply) }
    public nonisolated static var emailSummaryEnabledSnapshot: Bool { isEnabled(Keys.emailSummary) }
    public nonisolated static var notificationsEnabledSnapshot: Bool {
        UserDefaults.standard.object(forKey: Keys.notifications) as? Bool ?? false
    }

    /// Effective visibility: a feature that needs AI is hidden when the master AI switch is off.
    public var showsStories: Bool { isLLMEnabled && isStoriesEnabled }
    public var showsBrief: Bool { isLLMEnabled && isBriefEnabled }
    public var showsEmailSummary: Bool { isLLMEnabled && isEmailSummaryEnabled }

    fileprivate enum Keys {
        static let llm = "settings.feature.llmEnabled"
        static let stories = "settings.feature.storiesEnabled"
        static let brief = "settings.feature.briefEnabled"
        static let quickReply = "settings.feature.quickReplyEnabled"
        static let emailSummary = "settings.feature.emailSummaryEnabled"
        static let notifications = "settings.feature.notificationsEnabled"
    }

    private let defaults: UserDefaults

    @Published public var isLLMEnabled: Bool {
        didSet { defaults.set(isLLMEnabled, forKey: Keys.llm) }
    }

    @Published public var isStoriesEnabled: Bool {
        didSet { defaults.set(isStoriesEnabled, forKey: Keys.stories) }
    }

    @Published public var isBriefEnabled: Bool {
        didSet { defaults.set(isBriefEnabled, forKey: Keys.brief) }
    }

    @Published public var isQuickReplyEnabled: Bool {
        didSet { defaults.set(isQuickReplyEnabled, forKey: Keys.quickReply) }
    }

    @Published public var isEmailSummaryEnabled: Bool {
        didSet { defaults.set(isEmailSummaryEnabled, forKey: Keys.emailSummary) }
    }

    /// Off by default: the user opts in, which also triggers the system permission prompt.
    @Published public var isNotificationsEnabled: Bool {
        didSet { defaults.set(isNotificationsEnabled, forKey: Keys.notifications) }
    }

    /// Re-reads toggles after iCloud sync changed them.
    public func reloadFromDefaults() {
        let next = FeatureFlagsStore(userDefaults: defaults)
        if isLLMEnabled != next.isLLMEnabled { isLLMEnabled = next.isLLMEnabled }
        if isStoriesEnabled != next.isStoriesEnabled { isStoriesEnabled = next.isStoriesEnabled }
        if isBriefEnabled != next.isBriefEnabled { isBriefEnabled = next.isBriefEnabled }
        if isQuickReplyEnabled != next.isQuickReplyEnabled { isQuickReplyEnabled = next.isQuickReplyEnabled }
        if isEmailSummaryEnabled != next.isEmailSummaryEnabled { isEmailSummaryEnabled = next.isEmailSummaryEnabled }
    }

    public init(userDefaults: UserDefaults = .standard) {
        self.defaults = userDefaults
        self.isLLMEnabled = userDefaults.object(forKey: Keys.llm) as? Bool ?? true
        self.isStoriesEnabled = userDefaults.object(forKey: Keys.stories) as? Bool ?? true
        self.isBriefEnabled = userDefaults.object(forKey: Keys.brief) as? Bool ?? true
        self.isQuickReplyEnabled = userDefaults.object(forKey: Keys.quickReply) as? Bool ?? true
        self.isEmailSummaryEnabled = userDefaults.object(forKey: Keys.emailSummary) as? Bool ?? true
        self.isNotificationsEnabled = userDefaults.object(forKey: Keys.notifications) as? Bool ?? false
    }
}
