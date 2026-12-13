import Foundation

public actor DailyBriefingEngine {
    public static let shared = DailyBriefingEngine()

    private let maxCloudCandidatesPerBucket = 12
    private var inFlight: Task<DailyBriefingPayload, Never>?

    /// Builds the brief. Runs in its own task so a screen closing or re-rendering can't cancel it halfway,
    /// and concurrent callers (dashboard and Brief screen) share one run.
    public func buildPayload(from emails: [EmailListItem], sinceDate: Date?) async -> DailyBriefingPayload {
        if let inFlight {
            return await inFlight.value
        }
        let task = Task { await self.generatePayload(from: emails, sinceDate: sinceDate) }
        inFlight = task
        let payload = await task.value
        inFlight = nil
        return payload
    }

    private func generatePayload(from emails: [EmailListItem], sinceDate: Date?) async -> DailyBriefingPayload {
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

        let emailById = Dictionary(includedEmails.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let response: DailyBriefLLMResponse
        var usedFallback = false
        do {
            do {
                response = try await LLMProviderRouter.shared.generateDailyBrief(candidates: candidates)
            } catch OnDeviceAIServiceError.contentBlocked {
                // An email's body tripped Apple's guardrails; retry once with subject + snippet only.
                logWarning("Brief blocked by on-device guardrails; retrying without body excerpts", category: "Brief")
                response = try await LLMProviderRouter.shared.generateDailyBrief(candidates: Self.withoutExcerpts(candidates))
            }
        } catch {
            // Still failing: summarize each section on its own so one bad email only affects its section,
            // and list the rest as-is. The brief always shows something.
            logWarning("Brief generation failed (\(error)); building it section by section", category: "Brief")
            let built = await sectionBySectionResponse(Self.withoutExcerpts(candidates))
            response = built.response
            usedFallback = built.usedFallback
        }

        var payload = DailyBriefMapper.payload(
            from: response,
            emailById: emailById,
            generatedAt: Date(),
            sinceDate: sinceDate
        )
        if payload.sections.isEmpty {
            // The model returned nothing usable; show the candidates directly.
            payload = DailyBriefMapper.payload(
                from: Self.plainResponse(candidates),
                emailById: emailById,
                generatedAt: Date(),
                sinceDate: sinceDate
            )
            usedFallback = true
        }
        Telemetry.event("daily_briefing.generate.completed", metadata: [
            "candidate_count": "\(candidateCount)",
            "item_count": "\(payload.items.count)",
            "section_count": "\(payload.sections.count)",
            "fallback": "\(usedFallback)",
            "can_generate": "true",
            "elapsed_ms": "\(Int(Date().timeIntervalSince(startedAt) * 1000))"
        ])
        return payload
    }

    /// One model call per section. Sections the model can't handle are listed as subject + preview.
    private func sectionBySectionResponse(_ candidates: DailyBriefCandidates) async -> (response: DailyBriefLLMResponse, usedFallback: Bool) {
        var sections: [DailyBriefLLMSection] = []
        var intro: String?
        var usedFallback = false
        for kind in BriefingSectionKind.allCases {
            let only = Self.only(kind, from: candidates)
            let bucket = Self.bucket(kind, in: only)
            guard !bucket.isEmpty else { continue }
            if let response = try? await LLMProviderRouter.shared.generateDailyBrief(candidates: only),
               let section = response.sections.first(where: { $0.kind == kind && !$0.items.isEmpty }) {
                sections.append(section)
                if intro == nil, !response.introText.isEmpty { intro = response.introText }
            } else {
                sections.append(Self.plainSection(kind, bucket))
                usedFallback = true
            }
        }
        return (DailyBriefLLMResponse(introText: intro ?? Self.fallbackIntro, sections: sections), usedFallback)
    }

    static let fallbackIntro = "Here's what's waiting for you today. Some emails are shown as-is because they couldn't be summarized on this device."

    /// The brief without AI: each candidate listed with its preview text.
    static func plainResponse(_ candidates: DailyBriefCandidates) -> DailyBriefLLMResponse {
        let sections = BriefingSectionKind.allCases.compactMap { kind -> DailyBriefLLMSection? in
            let bucket = bucket(kind, in: candidates)
            return bucket.isEmpty ? nil : plainSection(kind, bucket)
        }
        return DailyBriefLLMResponse(introText: fallbackIntro, sections: sections)
    }

    static func plainSection(_ kind: BriefingSectionKind, _ bucket: [DailyBriefEmailCandidate]) -> DailyBriefLLMSection {
        DailyBriefLLMSection(
            kind: kind,
            title: nil,
            items: bucket.map { candidate in
                let preview = candidate.snippet.trimmingCharacters(in: .whitespacesAndNewlines)
                return DailyBriefLLMItem(
                    emailId: candidate.emailId,
                    summary: preview.isEmpty ? candidate.subject : "\(candidate.subject): \(preview)",
                    actionItems: nil,
                    sourceLabel: candidate.senderName ?? candidate.sender
                )
            }
        )
    }

    static func bucket(_ kind: BriefingSectionKind, in candidates: DailyBriefCandidates) -> [DailyBriefEmailCandidate] {
        switch kind {
        case .urgentToday: return candidates.urgentToday
        case .criticalReminders: return candidates.criticalReminders
        case .unreadFromYesterday: return candidates.unreadFromYesterday
        case .receiptsAndTransactions: return candidates.receiptsAndTransactions
        }
    }

    static func only(_ kind: BriefingSectionKind, from candidates: DailyBriefCandidates) -> DailyBriefCandidates {
        DailyBriefCandidates(
            todayDate: candidates.todayDate,
            yesterdayDate: candidates.yesterdayDate,
            urgentToday: kind == .urgentToday ? candidates.urgentToday : [],
            criticalReminders: kind == .criticalReminders ? candidates.criticalReminders : [],
            unreadFromYesterday: kind == .unreadFromYesterday ? candidates.unreadFromYesterday : [],
            receiptsAndTransactions: kind == .receiptsAndTransactions ? candidates.receiptsAndTransactions : []
        )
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
