import Foundation

public actor DailyBriefingEngine {
    public static let shared = DailyBriefingEngine()

    private let maxCloudCandidatesPerBucket = 12

    public func buildPayload(from emails: [EmailListItem], sinceDate: Date?) async -> DailyBriefingPayload {
        let startedAt = Date()
        let capability = await LLMProviderRouter.shared.briefGenerationCapability()
        guard capability == .ready else {
            Telemetry.event("daily_briefing.generate.completed", metadata: [
                "candidate_count": "0",
                "item_count": "0",
                "can_generate": "false",
                "capability": "\(capability)",
                "elapsed_ms": "\(Int(Date().timeIntervalSince(startedAt) * 1000))"
            ])
            return emptyPayload(sinceDate: sinceDate, capability: capability)
        }

        let settings = await LLMSettingsStore.shared.currentSettings()
        let includedEmails = await includedAccounts(from: emails)
        var candidates = buildCandidates(from: includedEmails, briefProvider: settings.briefProvider)
        candidates = await withCachedExcerpts(candidates, emails: includedEmails)
        let candidateCount = candidates.urgentToday.count
            + candidates.criticalReminders.count
            + candidates.unreadFromYesterday.count
            + candidates.receiptsAndTransactions.count

        guard candidateCount > 0 else {
            Telemetry.event("daily_briefing.generate.completed", metadata: [
                "candidate_count": "0",
                "item_count": "0",
                "can_generate": "true",
                "elapsed_ms": "\(Int(Date().timeIntervalSince(startedAt) * 1000))"
            ])
            return DailyBriefingPayload(
                generatedAt: Date(),
                sinceDate: sinceDate,
                introText: "Your inbox looks clear — no urgent items, reminders, or receipts to highlight today.",
                sections: []
            )
        }

        let emailById = Dictionary(uniqueKeysWithValues: includedEmails.map { ($0.id, $0) })
        do {
            let response: DailyBriefLLMResponse
            do {
                response = try await LLMProviderRouter.shared.generateDailyBrief(candidates: candidates)
            } catch OnDeviceAIServiceError.contentBlocked {
                // One email's body tripped Apple's guardrails; retry once with subject + snippet only.
                logWarning("Brief blocked by on-device guardrails; retrying without body excerpts", category: "Brief")
                response = try await LLMProviderRouter.shared.generateDailyBrief(candidates: Self.withoutExcerpts(candidates))
            }
            let payload = DailyBriefMapper.payload(
                from: response,
                emailById: emailById,
                generatedAt: Date(),
                sinceDate: sinceDate
            )
            Telemetry.event("daily_briefing.generate.completed", metadata: [
                "candidate_count": "\(candidateCount)",
                "item_count": "\(payload.items.count)",
                "section_count": "\(payload.sections.count)",
                "can_generate": "true",
                "elapsed_ms": "\(Int(Date().timeIntervalSince(startedAt) * 1000))"
            ])
            return payload
        } catch {
            logError("Daily brief generation failed: \(error)", category: "Brief")
            Telemetry.event("daily_briefing.generate.failed", metadata: [
                "candidate_count": "\(candidateCount)",
                "error_type": "\(type(of: error))",
                "elapsed_ms": "\(Int(Date().timeIntervalSince(startedAt) * 1000))"
            ])
            return DailyBriefingPayload(
                generatedAt: Date(),
                sinceDate: sinceDate,
                introText: "Couldn't generate your brief right now. Try refreshing in a moment.",
                sections: []
            )
        }
    }

    static func withoutExcerpts(_ candidates: DailyBriefCandidates) -> DailyBriefCandidates {
        func strip(_ list: [DailyBriefEmailCandidate]) -> [DailyBriefEmailCandidate] {
            list.map { var c = $0; c.bodyExcerpt = nil; return c }
        }
        return DailyBriefCandidates(
            todayDate: candidates.todayDate,
            yesterdayDate: candidates.yesterdayDate,
            urgentToday: strip(candidates.urgentToday),
            criticalReminders: strip(candidates.criticalReminders),
            unreadFromYesterday: strip(candidates.unreadFromYesterday),
            receiptsAndTransactions: strip(candidates.receiptsAndTransactions)
        )
    }

    /// Adds short body excerpts from the local email cache so the model sees more than the 200-char snippet.
    private func withCachedExcerpts(_ candidates: DailyBriefCandidates, emails: [EmailListItem]) async -> DailyBriefCandidates {
        let gmailIdByEmailId = Dictionary(emails.map { ($0.id, $0.gmail_id) }, uniquingKeysWith: { first, _ in first })
        func enrich(_ list: [DailyBriefEmailCandidate]) async -> [DailyBriefEmailCandidate] {
            var out: [DailyBriefEmailCandidate] = []
            out.reserveCapacity(list.count)
            for var candidate in list {
                if let gmailId = gmailIdByEmailId[candidate.emailId],
                   let detail = await EmailCache.shared.loadEmailDetail(gmailId: gmailId) {
                    let text = EmailTextExtractor.promptText(for: detail, maxCharacters: 600)
                    if text.count > candidate.snippet.count {
                        candidate.bodyExcerpt = text
                    }
                }
                out.append(candidate)
            }
            return out
        }
        return DailyBriefCandidates(
            todayDate: candidates.todayDate,
            yesterdayDate: candidates.yesterdayDate,
            urgentToday: await enrich(candidates.urgentToday),
            criticalReminders: await enrich(candidates.criticalReminders),
            unreadFromYesterday: await enrich(candidates.unreadFromYesterday),
            receiptsAndTransactions: await enrich(candidates.receiptsAndTransactions)
        )
    }

    private func emptyPayload(sinceDate: Date?, capability: AIGenerationCapability) -> DailyBriefingPayload {
        let introText: String
        switch capability {
        case .ready:
            introText = "Your inbox looks clear — no urgent items, reminders, or receipts to highlight today."
        case .onDeviceUnavailable:
            introText = "Turn on Apple Intelligence in System Settings to generate your daily brief on device, or switch Brief to a cloud model in Settings."
        case .missingAPIKey(let provider):
            introText = "Add a \(provider.displayName) API key in Settings to generate your daily executive brief."
        case .disabled:
            introText = "AI features are turned off. Turn them on under Settings → Core Plugins to generate your daily brief."
        }

        return DailyBriefingPayload(
            generatedAt: Date(),
            sinceDate: sinceDate,
            introText: introText,
            sections: []
        )
    }

    private func buildCandidates(from emails: [EmailListItem], briefProvider: LLMProvider) -> DailyBriefCandidates {
        let maxCandidatesPerBucket = briefProvider == .onDevice
            ? OnDeviceAIService.maxCandidatesPerBucket
            : maxCloudCandidatesPerBucket

        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let yesterday = calendar.date(byAdding: .day, value: -1, to: today) ?? today

        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withFullDate]
        let todayLabel = formatter.string(from: today)
        let yesterdayLabel = formatter.string(from: yesterday)

        let prefs = BriefPreferences.load()
        var urgentToday: [EmailListItem] = []
        var criticalReminders: [EmailListItem] = []
        var unreadFromYesterday: [EmailListItem] = []
        var receipts: [EmailListItem] = []
        var seenIds = Set<Int>()

        for email in emails {
            guard isInInbox(email), let received = isoDate(from: email.received_at) else { continue }
            if prefs.excludes(sender: email.sender) { continue }
            let receivedDay = calendar.startOfDay(for: received)

            if isReceiptOrTransaction(email), receivedDay >= yesterday {
                append(email, to: &receipts, seen: &seenIds)
            }

            if isReminderCandidate(email), !email.is_read {
                append(email, to: &criticalReminders, seen: &seenIds)
            }

            if calendar.isDate(receivedDay, inSameDayAs: yesterday), !email.is_read, !isNewsletterOrPromo(email) {
                append(email, to: &unreadFromYesterday, seen: &seenIds)
            }

            if calendar.isDateInToday(received), !email.is_read, !isNewsletterOrPromo(email) {
                append(email, to: &urgentToday, seen: &seenIds)
            }
        }

        return DailyBriefCandidates(
            todayDate: todayLabel,
            yesterdayDate: yesterdayLabel,
            urgentToday: prefs.includes(.urgentToday) ? mapCandidates(Array(urgentToday.prefix(maxCandidatesPerBucket))) : [],
            criticalReminders: prefs.includes(.criticalReminders) ? mapCandidates(Array(criticalReminders.prefix(maxCandidatesPerBucket))) : [],
            unreadFromYesterday: prefs.includes(.unreadFromYesterday) ? mapCandidates(Array(unreadFromYesterday.prefix(maxCandidatesPerBucket))) : [],
            receiptsAndTransactions: prefs.includes(.receiptsAndTransactions) ? mapCandidates(Array(receipts.prefix(maxCandidatesPerBucket))) : []
        )
    }

    private func append(_ email: EmailListItem, to list: inout [EmailListItem], seen: inout Set<Int>) {
        guard seen.insert(email.id).inserted else { return }
        list.append(email)
    }

    private func mapCandidates(_ emails: [EmailListItem]) -> [DailyBriefEmailCandidate] {
        emails.map { email in
            DailyBriefEmailCandidate(
                emailId: email.id,
                sender: email.sender,
                senderName: email.sender_name,
                subject: email.subject,
                snippet: email.snippet,
                receivedAt: email.received_at,
                isRead: email.is_read,
                labels: email.labels
            )
        }
    }

    private func includedAccounts(from emails: [EmailListItem]) async -> [EmailListItem] {
        // One lookup per account instead of one actor hop per email.
        var includedByAccount: [String: Bool] = [:]
        for account in Set(emails.map(\.account_email)) {
            includedByAccount[account] = await AccountInclusionStore.shared.isIncludedInDailyBriefing(accountEmail: account)
        }
        return emails.filter { includedByAccount[$0.account_email] ?? false }
    }

    private func isInInbox(_ email: EmailListItem) -> Bool {
        email.labels.contains { $0.uppercased() == "INBOX" }
    }

    private func isNewsletterOrPromo(_ email: EmailListItem) -> Bool {
        let subject = email.subject.lowercased()
        let labels = Set(email.labels.map { $0.uppercased() })

        if labels.contains("CATEGORY_PROMOTIONS") || labels.contains("CATEGORY_FORUMS") || labels.contains("CATEGORY_SOCIAL") {
            return true
        }
        if subject.contains("newsletter") || subject.contains("digest") || subject.contains("weekly roundup") {
            return true
        }
        if subject.contains("unsubscribe") && !isReceiptOrTransaction(email) {
            return true
        }
        return false
    }

    private func isReceiptOrTransaction(_ email: EmailListItem) -> Bool {
        let subject = email.subject.lowercased()
        let snippet = email.snippet.lowercased()
        let sender = email.sender.lowercased()
        let labels = Set(email.labels.map { $0.uppercased() })

        if labels.contains("CATEGORY_PURCHASES") || labels.contains("CATEGORY_UPDATES") {
            return true
        }

        let keywords = [
            "receipt", "invoice", "order", "payment", "transaction", "charged", "billing",
            "statement", "shipped", "delivery", "refund", "purchase", "subscription",
            "your order", "order confirmation", "payment received", "account activity"
        ]
        if keywords.contains(where: { subject.contains($0) || snippet.contains($0) }) {
            return true
        }
        if sender.contains("billing") || sender.contains("payments") || sender.contains("orders@") {
            return true
        }
        return false
    }

    private func isReminderCandidate(_ email: EmailListItem) -> Bool {
        let subject = email.subject.lowercased()
        let snippet = email.snippet.lowercased()
        let sender = email.sender.lowercased()
        let labels = Set(email.labels.map { $0.uppercased() })

        if labels.contains("CATEGORY_UPDATES") && isReceiptOrTransaction(email) {
            return false
        }
        if sender.contains("calendar") || subject.contains("invite") || subject.contains("invitation") {
            return true
        }
        let keywords = ["reminder", "due", "deadline", "expires", "expiration", "action required", "overdue", "renewal"]
        return keywords.contains { subject.contains($0) || snippet.contains($0) }
    }

    private func isoDate(from value: String) -> Date? {
        EmailListItemDisplay.parseReceivedAt(value)
    }
}
