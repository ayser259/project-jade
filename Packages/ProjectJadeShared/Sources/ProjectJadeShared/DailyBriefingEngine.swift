import Foundation

public actor DailyBriefingEngine {
    public static let shared = DailyBriefingEngine()

    private let maxCloudCandidatesPerBucket = 12
    private var inFlight: Task<DailyBriefingPayload, Never>?

    /// Builds the brief. Runs in its own task so a screen closing or re-rendering can't cancel it halfway,
    /// and concurrent callers (dashboard and Brief screen) share one run.
    ///
    /// Saved to iCloud so the user's other devices show the same brief. `overwrite` (an explicit
    /// Regenerate) replaces the day's copy there; otherwise a copy another device saved first wins
    /// and is returned instead of this one.
    public func buildPayload(from emails: [EmailListItem], sinceDate: Date?, overwrite: Bool = false) async -> DailyBriefingPayload {
        if let inFlight {
            return await inFlight.value
        }
        let task = Task { () -> DailyBriefingPayload in
            let payload = await self.generatePayload(from: emails, sinceDate: sinceDate)
            return await Self.publish(payload, overwrite: overwrite)
        }
        inFlight = task
        let payload = await task.value
        inFlight = nil
        return payload
    }

    private static func publish(_ payload: DailyBriefingPayload, overwrite: Bool) async -> DailyBriefingPayload {
        guard !payload.sections.isEmpty, !payload.introText.hasPrefix("Couldn't generate") else { return payload }
        let key = sharedDayKey(payload.generatedAt)
        if overwrite {
            await AIResultsCloudStore.shared.save(payload, kind: .dailyBrief, key: key)
            return payload
        }
        let existing = await AIResultsCloudStore.shared.saveIfAbsent(payload, kind: .dailyBrief, key: key)
        return BriefConvergence.winner(ours: payload, serverExisting: existing)
    }

    /// Today's brief as saved in iCloud by any of the user's devices (always asks iCloud afresh).
    public func sharedPayloadForToday() async -> DailyBriefingPayload? {
        let shared = await AIResultsCloudStore.shared.fetch(DailyBriefingPayload.self, kind: .dailyBrief, key: Self.sharedDayKey(Date()), fresh: true)
        guard let shared, Calendar.current.isDateInToday(shared.generatedAt) else { return nil }
        return shared
    }

    static func sharedDayKey(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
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
            from: Self.withMissingCandidates(Self.keepingCandidateSections(response, candidates: candidates), candidates: candidates),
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

    /// Items stay in the section the selector chose, and only selected emails appear (the model can
    /// otherwise move items around or pull in an unrelated email id).
    static func keepingCandidateSections(_ response: DailyBriefLLMResponse, candidates: DailyBriefCandidates) -> DailyBriefLLMResponse {
        var kindById: [Int: BriefingSectionKind] = [:]
        for kind in BriefingSectionKind.allCases {
            for candidate in bucket(kind, in: candidates) { kindById[candidate.emailId] = kind }
        }
        var itemsByKind: [BriefingSectionKind: [DailyBriefLLMItem]] = [:]
        for item in response.sections.flatMap(\.items) {
            guard let kind = kindById[item.emailId] else { continue }
            itemsByKind[kind, default: []].append(item)
        }
        let sections = BriefingSectionKind.allCases.compactMap { kind -> DailyBriefLLMSection? in
            guard let items = itemsByKind[kind], !items.isEmpty else { return nil }
            return DailyBriefLLMSection(kind: kind, title: nil, items: items)
        }
        return DailyBriefLLMResponse(introText: response.introText, sections: sections)
    }

    /// The model sometimes drops items. Anything picked for "needs reply" or "deadlines" must still appear,
    /// so add those back as subject + preview. Receipts and unread mail may be trimmed.
    static func withMissingCandidates(_ response: DailyBriefLLMResponse, candidates: DailyBriefCandidates) -> DailyBriefLLMResponse {
        var sections = response.sections
        let mentioned = Set(sections.flatMap { $0.items.map(\.emailId) })
        for kind in [BriefingSectionKind.urgentToday, .criticalReminders] {
            let missing = bucket(kind, in: candidates).filter { !mentioned.contains($0.emailId) }
            guard !missing.isEmpty else { continue }
            let extra = plainSection(kind, missing).items
            if let index = sections.firstIndex(where: { $0.kind == kind }) {
                sections[index] = DailyBriefLLMSection(kind: kind, title: nil, items: sections[index].items + extra)
            } else {
                sections.append(DailyBriefLLMSection(kind: kind, title: nil, items: extra))
            }
        }
        return DailyBriefLLMResponse(introText: response.introText, sections: sections)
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
        let windowStart = calendar.date(byAdding: .day, value: -(BriefCandidateSelector.lookbackDays - 1), to: today) ?? yesterday

        // Spelled-out dates so the model gets weekdays right ("Monday" vs "tomorrow").
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "EEEE, MMMM d, yyyy"
        let prefs = BriefPreferences.load()

        var needsReply: [EmailListItem] = []
        var deadlines: [EmailListItem] = []
        var money: [EmailListItem] = []
        var unread: [EmailListItem] = []
        var receivedById: [Int: Date] = [:]
        var seenThreads = Set<String>()

        for email in emails {
            guard isInInbox(email), let received = isoDate(from: email.received_at), received >= windowStart else { continue }
            if prefs.excludes(sender: email.sender) || prefs.score(for: email.sender) <= -2 { continue }
            // One entry per conversation.
            guard seenThreads.insert(email.thread_id.isEmpty ? email.gmail_id : email.thread_id).inserted else { continue }
            receivedById[email.id] = received
            switch BriefCandidateSelector.bucket(for: email) {
            case .needsReply: needsReply.append(email)
            case .deadline: deadlines.append(email)
            case .money: money.append(email)
            case .unread: unread.append(email)
            case .noise: continue
            }
        }

        let receivedAt: (EmailListItem) -> Date = { receivedById[$0.id] ?? .distantPast }
        func top(_ list: [EmailListItem], limit: Int) -> [DailyBriefEmailCandidate] {
            let ranked = BriefCandidateSelector.rank(list, received: receivedAt)
            // More / Less feedback outranks recency; ties keep the selector's order.
            let scored = ranked.enumerated().sorted { a, b in
                let sa = prefs.score(for: a.element.sender), sb = prefs.score(for: b.element.sender)
                return sa != sb ? sa > sb : a.offset < b.offset
            }.map(\.element)
            return mapCandidates(Array(scored.prefix(limit)))
        }

        return DailyBriefCandidates(
            todayDate: formatter.string(from: today),
            yesterdayDate: formatter.string(from: yesterday),
            urgentToday: prefs.includes(.urgentToday) ? top(needsReply, limit: maxCandidatesPerBucket) : [],
            criticalReminders: prefs.includes(.criticalReminders) ? top(deadlines, limit: maxCandidatesPerBucket) : [],
            unreadFromYesterday: prefs.includes(.unreadFromYesterday) ? top(unread, limit: min(5, maxCandidatesPerBucket)) : [],
            receiptsAndTransactions: prefs.includes(.receiptsAndTransactions) ? top(money, limit: min(6, maxCandidatesPerBucket)) : []
        )
    }

    private func mapCandidates(_ emails: [EmailListItem]) -> [DailyBriefEmailCandidate] {
        emails.map { email in
            DailyBriefEmailCandidate(
                emailId: email.id,
                sender: email.sender,
                senderName: email.sender_name,
                subject: email.subject,
                snippet: email.snippet,
                receivedAt: isoDate(from: email.received_at).map { Self.readableTime.string(from: $0) } ?? email.received_at,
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




    private static let readableTime: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "EEE, MMM d, h:mm a"
        return formatter
    }()

    private func isoDate(from value: String) -> Date? {
        EmailListItemDisplay.parseReceivedAt(value)
    }
}
