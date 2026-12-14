import Foundation

/// Per-day request caps per AI feature so background or repeated refreshes cannot burn tokens unchecked.
/// Counts reset at local midnight. Features without an explicit cap use `defaultDailyLimit`.
public actor LLMUsageBudget {
    public static let shared = LLMUsageBudget()

    public static let defaultDailyLimit = 60

    /// Caps chosen so normal use never hits them, but a refresh loop or a large backlog cannot run away.
    public static let dailyLimits: [String: Int] = [
        "stories.summarize": 40,
        "email.summary": 80,
        "reply.smart": 60,
        "mailbox.analysis": 6,
        "briefing.generate": 10
    ]

    private let defaults: UserDefaults
    private let storageKey = "llm.usage.budget.v1"

    public init(userDefaults: UserDefaults = .standard) {
        self.defaults = userDefaults
    }

    /// Records one request for `feature` and returns false (without recording) when today's cap is reached.
    public func consume(feature: String, now: Date = Date()) -> Bool {
        var state = load(now: now)
        let limit = Self.dailyLimits[feature] ?? Self.defaultDailyLimit
        let used = state.counts[feature] ?? 0
        guard used < limit else {
            Telemetry.event("llm.budget.exhausted", metadata: ["feature": feature, "limit": "\(limit)"])
            return false
        }
        state.counts[feature] = used + 1
        save(state)
        return true
    }

    public func usedToday(feature: String, now: Date = Date()) -> Int {
        load(now: now).counts[feature] ?? 0
    }

    public func remainingToday(feature: String, now: Date = Date()) -> Int {
        let limit = Self.dailyLimits[feature] ?? Self.defaultDailyLimit
        return max(0, limit - usedToday(feature: feature, now: now))
    }

    private struct State: Codable {
        var dayKey: String
        var counts: [String: Int]
    }

    private func dayKey(for date: Date) -> String {
        let components = Calendar.current.dateComponents([.year, .month, .day], from: date)
        return "\(components.year ?? 0)-\(components.month ?? 0)-\(components.day ?? 0)"
    }

    private func load(now: Date) -> State {
        let today = dayKey(for: now)
        guard let data = defaults.data(forKey: storageKey),
              let state = try? JSONDecoder().decode(State.self, from: data),
              state.dayKey == today else {
            return State(dayKey: today, counts: [:])
        }
        return state
    }

    private func save(_ state: State) {
        if let data = try? JSONEncoder().encode(state) {
            defaults.set(data, forKey: storageKey)
        }
    }
}
