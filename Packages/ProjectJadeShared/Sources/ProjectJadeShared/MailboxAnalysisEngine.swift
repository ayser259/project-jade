import Foundation

/// Per-sender roll-up used by the mailbox analysis screen.
public struct MailboxSenderStat: Identifiable, Sendable, Hashable {
    public var id: String { email }
    public let email: String
    public let name: String
    public let total: Int
    public let unread: Int
    public let isBulk: Bool

    public var unreadRatio: Double { total == 0 ? 0 : Double(unread) / Double(total) }
}

public struct MailboxCategoryStat: Identifiable, Sendable, Hashable {
    public var id: String { name }
    public let name: String
    public let count: Int
    public let unread: Int
}

public struct MailboxVolumeDay: Identifiable, Sendable, Hashable {
    public var id: Date { date }
    public let date: Date
    public let count: Int
}

/// Numbers-only analysis of the cached inbox. Computed locally with no network or AI calls.
public struct MailboxAnalysis: Sendable {
    public let windowDays: Int
    public let generatedAt: Date
    public let totalEmails: Int
    public let unreadEmails: Int
    public let uniqueSenders: Int
    public let accountCount: Int
    public let lastSevenDays: Int
    public let previousSevenDays: Int
    public let busiestHour: Int?
    public let dailyVolume: [MailboxVolumeDay]
    public let categories: [MailboxCategoryStat]
    public let topSenders: [MailboxSenderStat]
    /// Bulk senders that keep sending and are almost never opened.
    public let unsubscribeCandidates: [MailboxSenderStat]
    /// People (non-bulk) with unread mail, so real conversations don't get lost.
    public let waitingOnYou: [MailboxSenderStat]

    public var unreadRatio: Double { totalEmails == 0 ? 0 : Double(unreadEmails) / Double(totalEmails) }
    public var bulkShare: Double {
        let bulk = categories.filter { $0.name != "Primary" }.reduce(0) { $0 + $1.count }
        return totalEmails == 0 ? 0 : Double(bulk) / Double(totalEmails)
    }
    /// Percent change of the last 7 days against the 7 before; nil when there is no baseline.
    public var weekOverWeekChange: Double? {
        guard previousSevenDays > 0 else { return nil }
        return Double(lastSevenDays - previousSevenDays) / Double(previousSevenDays)
    }
    public var isEmpty: Bool { totalEmails == 0 }
}

/// AI-written narrative on top of `MailboxAnalysis` (sent numbers only, never email content).
public struct MailboxAnalysisNarrative: Codable, Sendable, Equatable {
    public struct Recommendation: Codable, Sendable, Equatable, Hashable {
        public let title: String
        public let detail: String
    }

    public let headline: String
    public let observations: [String]
    public let recommendations: [Recommendation]
    public var generatedAt: Date?
}

public enum MailboxAnalysisEngine {
    public static let defaultWindowDays = 30

    /// Analyzes the cached inbox snapshot (all connected accounts).
    public static func analyzeCachedInbox(windowDays: Int = defaultWindowDays, now: Date = Date()) async -> MailboxAnalysis {
        let emails = await DashboardDataManager.shared.loadCachedSnapshot()?.allEmails ?? []
        return analyze(emails, windowDays: windowDays, now: now)
    }

    public static func analyze(
        _ emails: [EmailListItem],
        windowDays: Int = defaultWindowDays,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> MailboxAnalysis {
        let windowStart = calendar.date(byAdding: .day, value: -windowDays, to: now) ?? now
        let dated: [(EmailListItem, Date)] = emails.compactMap { email in
            guard let date = EmailListItemDisplay.parseReceivedAt(email.received_at),
                  date >= windowStart, date <= now.addingTimeInterval(3600) else { return nil }
            return (email, date)
        }

        // Volume by day (last 14 days, zero-filled) and week-over-week.
        let today = calendar.startOfDay(for: now)
        var countsByDay: [Date: Int] = [:]
        var countsByHour: [Int: Int] = [:]
        for (_, date) in dated {
            countsByDay[calendar.startOfDay(for: date), default: 0] += 1
            countsByHour[calendar.component(.hour, from: date), default: 0] += 1
        }
        let dailyVolume: [MailboxVolumeDay] = (0..<14).reversed().compactMap { offset in
            guard let day = calendar.date(byAdding: .day, value: -offset, to: today) else { return nil }
            return MailboxVolumeDay(date: day, count: countsByDay[day] ?? 0)
        }
        let sevenAgo = calendar.date(byAdding: .day, value: -7, to: now) ?? now
        let fourteenAgo = calendar.date(byAdding: .day, value: -14, to: now) ?? now
        let lastSeven = dated.filter { $0.1 >= sevenAgo }.count
        let previousSeven = dated.filter { $0.1 >= fourteenAgo && $0.1 < sevenAgo }.count
        let busiestHour = countsByHour.max { lhs, rhs in
            lhs.value == rhs.value ? lhs.key > rhs.key : lhs.value < rhs.value
        }?.key

        // Categories.
        var categoryTotals: [String: (Int, Int)] = [:]
        for (email, _) in dated {
            let name = category(for: email)
            let current = categoryTotals[name] ?? (0, 0)
            categoryTotals[name] = (current.0 + 1, current.1 + (email.is_read ? 0 : 1))
        }
        let categories = categoryTotals
            .map { MailboxCategoryStat(name: $0.key, count: $0.value.0, unread: $0.value.1) }
            .sorted { $0.count > $1.count }

        // Senders.
        struct Accumulator { var name: String; var total = 0; var unread = 0; var bulk = 0 }
        var senders: [String: Accumulator] = [:]
        for (email, _) in dated {
            let key = normalizedSender(email.sender)
            guard !key.isEmpty else { continue }
            var acc = senders[key] ?? Accumulator(name: displayName(for: email))
            acc.total += 1
            if !email.is_read { acc.unread += 1 }
            if isBulk(email) { acc.bulk += 1 }
            senders[key] = acc
        }
        let senderStats = senders.map { key, acc in
            MailboxSenderStat(
                email: key,
                name: acc.name,
                total: acc.total,
                unread: acc.unread,
                isBulk: acc.bulk * 2 >= acc.total
            )
        }
        let topSenders = Array(senderStats.sorted {
            $0.total == $1.total ? $0.name < $1.name : $0.total > $1.total
        }.prefix(10))
        let unsubscribeCandidates = Array(senderStats
            .filter { $0.isBulk && $0.total >= 4 && $0.unreadRatio >= 0.8 }
            .sorted { $0.unread > $1.unread }
            .prefix(8))
        let waitingOnYou = Array(senderStats
            .filter { !$0.isBulk && $0.unread > 0 }
            .sorted { $0.unread == $1.unread ? $0.total > $1.total : $0.unread > $1.unread }
            .prefix(6))

        return MailboxAnalysis(
            windowDays: windowDays,
            generatedAt: now,
            totalEmails: dated.count,
            unreadEmails: dated.filter { !$0.0.is_read }.count,
            uniqueSenders: senders.count,
            accountCount: Set(dated.map { $0.0.account_email.lowercased() }).count,
            lastSevenDays: lastSeven,
            previousSevenDays: previousSeven,
            busiestHour: busiestHour,
            dailyVolume: dailyVolume,
            categories: categories,
            topSenders: topSenders,
            unsubscribeCandidates: unsubscribeCandidates,
            waitingOnYou: waitingOnYou
        )
    }

    static func category(for email: EmailListItem) -> String {
        let labels = Set(email.labels.map { $0.uppercased() })
        if labels.contains("CATEGORY_PROMOTIONS") { return "Promotions" }
        if labels.contains("CATEGORY_SOCIAL") { return "Social" }
        if labels.contains("CATEGORY_UPDATES") { return "Updates" }
        if labels.contains("CATEGORY_FORUMS") { return "Forums" }
        return "Primary"
    }

    static func isBulk(_ email: EmailListItem) -> Bool {
        if category(for: email) != "Primary" { return true }
        let sender = email.sender.lowercased()
        return ["noreply", "no-reply", "donotreply", "newsletter", "notifications@", "news@", "marketing", "mailer"]
            .contains { sender.contains($0) }
    }

    static func normalizedSender(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let open = trimmed.lastIndex(of: "<"), let close = trimmed.lastIndex(of: ">"), open < close {
            return String(trimmed[trimmed.index(after: open)..<close])
        }
        return trimmed
    }

    private static func displayName(for email: EmailListItem) -> String {
        if let name = email.sender_name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
            return name
        }
        return normalizedSender(email.sender)
    }

    // MARK: - AI narrative (on tap only, cached per day)

    private static let narrativeCacheKey = "mailbox.analysis.narrative.v1"

    public static func cachedNarrative(now: Date = Date(), calendar: Calendar = .current) -> MailboxAnalysisNarrative? {
        guard let data = UserDefaults.standard.data(forKey: narrativeCacheKey),
              let narrative = try? JSONDecoder().decode(MailboxAnalysisNarrative.self, from: data),
              let generatedAt = narrative.generatedAt,
              calendar.isDate(generatedAt, inSameDayAs: now) else { return nil }
        return narrative
    }

    /// Sends aggregate numbers (no subjects or bodies) to the selected AI provider. Costs one request; cached for the day.
    public static func generateNarrative(for analysis: MailboxAnalysis) async throws -> MailboxAnalysisNarrative {
        let prompt = """
        Here are statistics about one person's inbox over the last \(analysis.windowDays) days. \
        Write a short, practical read of how their email is going.
        Return JSON: { "headline": string (one sentence), "observations": [2-4 short strings], \
        "recommendations": [2-4 objects { "title": short imperative, "detail": one sentence }] }.
        Be specific with the numbers given. Do not invent numbers. Plain, friendly tone.

        \(promptFacts(for: analysis))
        """
        var narrative = try await LLMProviderRouter.shared.structured(
            MailboxAnalysisNarrative.self,
            feature: "mailbox.analysis",
            systemPrompt: "You are an email productivity coach. Output JSON only.",
            userPrompt: prompt,
            role: .standard,
            maxTokens: 1500,
            schema: .mailboxAnalysis
        )
        narrative.generatedAt = Date()
        if let data = try? JSONEncoder().encode(narrative) {
            UserDefaults.standard.set(data, forKey: narrativeCacheKey)
        }
        return narrative
    }

    static func promptFacts(for analysis: MailboxAnalysis) -> String {
        var lines: [String] = []
        lines.append("Emails received: \(analysis.totalEmails) (\(analysis.unreadEmails) still unread)")
        lines.append("Unique senders: \(analysis.uniqueSenders)")
        lines.append("Last 7 days: \(analysis.lastSevenDays); previous 7 days: \(analysis.previousSevenDays)")
        if let hour = analysis.busiestHour { lines.append("Busiest hour of day: \(hour):00") }
        lines.append("By category: " + analysis.categories.map { "\($0.name) \($0.count) (\($0.unread) unread)" }.joined(separator: ", "))
        // Sender names are kept, addresses dropped, to keep the prompt small and less identifying.
        lines.append("Top senders: " + analysis.topSenders.prefix(8).map {
            "\($0.name) \($0.total) (\($0.unread) unread\($0.isBulk ? ", bulk" : ""))"
        }.joined(separator: "; "))
        if !analysis.unsubscribeCandidates.isEmpty {
            lines.append("Rarely opened bulk senders: " + analysis.unsubscribeCandidates.map {
                "\($0.name) \($0.unread)/\($0.total) unread"
            }.joined(separator: "; "))
        }
        if !analysis.waitingOnYou.isEmpty {
            lines.append("People with unread mail: " + analysis.waitingOnYou.map {
                "\($0.name) \($0.unread)"
            }.joined(separator: "; "))
        }
        return lines.joined(separator: "\n")
    }
}
