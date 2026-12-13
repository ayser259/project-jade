//
//  MacUnifiedDashboardView.swift
//  ProjectJadeMac
//
//  Dashboard: greeting + widgets (brief, account updates, stories) + inbox feed.
//

import SwiftUI
import ProjectJadeShared

struct MacUnifiedDashboardView: View {
    @EnvironmentObject private var authManager: AuthManager
    @EnvironmentObject private var appearanceSettings: AppearanceSettingsStore
    let snapshot: DashboardDataSnapshot?
    let isRefreshing: Bool
    let refreshMessage: String?
    var onOpenMailbox: ((String) -> Void)?
    var onOpenCatchUp: ((EmailAccount?) -> Void)?
    var onOpenBrief: (() -> Void)?
    var onOpenStories: (() -> Void)?
    var onOpenLLMSettings: (() -> Void)?

    @State private var dailyBriefingPayload: DailyBriefingPayload?
    @State private var recentStories: [InsightCard] = []
    @State private var briefCapability: AIGenerationCapability = .onDeviceUnavailable
    @State private var isBriefGenerating = false
    @ObservedObject private var featureFlags = FeatureFlagsStore.shared

    private var calendar: Calendar { Calendar.current }



    private var firstName: String? {
        guard let fullName = authManager.accounts.first?.name, !fullName.isEmpty else { return nil }
        return fullName.components(separatedBy: " ").first
    }

    private var totalUnread: Int {
        guard let snapshot else { return 0 }
        let local = snapshot.emails.filter { CatchUpLoadSupport.isCatchUpEligible($0) }.count
        let gmailTotal = snapshot.accounts.compactMap(\.gmail_unread_count).reduce(0, +)
        return CatchUpLoadSupport.displayUnreadCount(
            localNonStarred: local,
            gmailInboxUnread: gmailTotal > 0 ? gmailTotal : nil
        )
    }

    private var totalStarred: Int {
        snapshot?.starredEmails.count ?? 0
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            twoColumnLayout
            stackedLayout
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(MacAppTheme.primaryBackground)
        .tint(appearanceSettings.resolvedPalette.accent)
        .navigationTitle("Dashboard")
        .task {
            await loadWidgetData()
        }
        .onChange(of: snapshot?.timestamp) { _, _ in
            Task { await loadRecentStories() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .briefingPayloadDidPersist)) { _ in
            Task { await refreshBriefBadge() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .llmAPIKeyChanged)) { _ in
            Task { await refreshBriefCapability() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .claudeAPIKeyChanged)) { _ in
            Task { await refreshBriefCapability() }
        }
    }

    // MARK: - Layout

    private var twoColumnLayout: some View {
        leftFeedColumn
            .padding(24)
    }

    private var stackedLayout: some View {
        leftFeedColumn
            .padding(24)
    }

    // MARK: - Left column

    private var leftFeedColumn: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                // Greeting
                greetingSection

                // Refresh progress
                if isRefreshing {
                    HStack {
                        Spacer(minLength: 0)
                        ProgressView()
                            .controlSize(.small)
                    }
                }
                if let refreshMessage {
                    Text(refreshMessage)
                        .font(.caption)
                        .foregroundStyle(MacAppTheme.secondaryText)
                }

                MacDailyBriefCard(
                    payload: dailyBriefingPayload,
                    briefCapability: briefCapability,
                    isGenerating: isBriefGenerating,
                    onRefresh: { refreshBrief() },
                    onOpenBrief: onOpenBrief,
                    onOpenLLMSettings: { onOpenLLMSettings?() }
                )

                // Account Updates
                MacAccountUpdatesCard(
                    unreadCount: totalUnread,
                    starredCount: totalStarred,
                    onCatchUp: onOpenCatchUp.map { handler in { handler(nil) } },
                    onViewMore: snapshot.flatMap { snap in
                        snap.accounts.first.map { acct in { self.onOpenMailbox?(acct.email) } }
                    }
                )

                // Stories Feed
                if featureFlags.showsStories {
                    MacStoriesFeedCard(
                        stories: recentStories,
                        onViewAll: onOpenStories
                    )
                }

                // Inbox feed
                if let snapshot, !snapshot.accounts.isEmpty {
                    MacDashboardSectionTitle("Inbox feed")
                    Text("By account")
                        .font(.caption)
                        .foregroundStyle(MacAppTheme.secondaryText.opacity(0.9))

                    accountSections(snapshot: snapshot)
                } else {
                    Text("No accounts loaded — refresh your mailbox.")
                        .font(.body)
                        .foregroundStyle(MacAppTheme.secondaryText)
                }

                MacInboxMetricsCard()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }


    // MARK: - Greeting

    private var greetingSection: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(timeLabel)
                .font(.system(size: 10, weight: .semibold))
                .tracking(1.2)
                .foregroundStyle(MacAppTheme.accent)
            Text(firstName ?? "Welcome back")
                .font(.title3.weight(.bold))
                .foregroundStyle(MacAppTheme.primaryText)
            Text(Date().formatted(.dateTime.weekday(.wide).month(.wide).day()))
                .font(.caption)
                .foregroundStyle(MacAppTheme.secondaryText)
        }
    }

    private var timeLabel: String {
        let h = Calendar.current.component(.hour, from: Date())
        switch h {
        case 0..<12: return "GOOD MORNING"
        case 12..<17: return "GOOD AFTERNOON"
        default: return "GOOD EVENING"
        }
    }

    // MARK: - Account sections

    @ViewBuilder
    private func accountSections(snapshot: DashboardDataSnapshot) -> some View {
        ForEach(snapshot.accounts, id: \.id) { account in
            accountRow(account: account, snapshot: snapshot)
        }
    }

    @ViewBuilder
    private func accountRow(account: EmailAccount, snapshot: DashboardDataSnapshot) -> some View {
        MacDashboardAccountSection(
            account: account,
            unread: unreadCount(for: account, snapshot: snapshot),
            starred: starredCount(for: account, snapshot: snapshot),
            total: totalCount(for: account, snapshot: snapshot),
            unreadSenderCount: unreadSenderCount(for: account, snapshot: snapshot),
            onViewMore: onOpenMailbox.map { open in { open(account.email) } },
            onCatchUp: (onOpenCatchUp != nil && unreadCount(for: account, snapshot: snapshot) > 0)
                ? { onOpenCatchUp?(account) }
                : nil
        )
    }

    private func unreadCount(for account: EmailAccount, snapshot: DashboardDataSnapshot) -> Int {
        let local = CatchUpLoadSupport.localUnreadCount(for: account.email, in: snapshot.emails)
        return CatchUpLoadSupport.displayUnreadCount(
            localNonStarred: local,
            gmailInboxUnread: account.gmail_unread_count
        )
    }

    private func starredCount(for account: EmailAccount, snapshot: DashboardDataSnapshot) -> Int {
        snapshot.starredEmails.filter { $0.account_email.lowercased() == account.email.lowercased() }.count
    }

    private func totalCount(for account: EmailAccount, snapshot: DashboardDataSnapshot) -> Int {
        snapshot.allEmails.filter { $0.account_email.lowercased() == account.email.lowercased() }.count
    }

    private func unreadSenderCount(for account: EmailAccount, snapshot: DashboardDataSnapshot) -> Int {
        let unread = snapshot.allEmails.filter {
            $0.account_email.lowercased() == account.email.lowercased() && !$0.is_read && !$0.is_starred
        }
        return Set(unread.map(\.sender)).count
    }

    // MARK: - Data loading

    private func loadWidgetData() async {
        await refreshBriefBadge()
        await refreshBriefCapability()
        await loadRecentStories()
    }

    private func refreshBriefBadge() async {
        if case .missingAPIKey = await LLMProviderRouter.shared.briefGenerationCapability() {
            await MainActor.run { dailyBriefingPayload = nil }
            return
        }
        guard let data = UserDefaults.standard.data(forKey: DailyBriefingDefaults.persistedPayloadKey),
              let payload = try? JSONDecoder().decode(DailyBriefingPayload.self, from: data) else {
            await MainActor.run { dailyBriefingPayload = nil }
            return
        }
        await MainActor.run { dailyBriefingPayload = payload }
    }

    private func refreshBriefCapability() async {
        let capability = await LLMProviderRouter.shared.briefGenerationCapability()
        await MainActor.run { briefCapability = capability }
    }

    private func loadRecentStories() async {
        let stories = await StoriesFeedStore.shared.stories()
        // One preview row per sender (newest story), matching the Stories screen.
        let newestPerSender = SenderStoryGroup.groups(from: stories).compactMap(\.stories.first)
        await MainActor.run { recentStories = Array(newestPerSender.prefix(3)) }
    }

    private func refreshBrief() {
        Task {
            guard briefCapability.allowsGeneration else { return }
            await MainActor.run {
                isBriefGenerating = true
                FeatureRefreshCenter.shared.began(.brief)
            }
            let built = await DailyBriefingEngine.shared.buildPayload(
                from: snapshot?.allEmails ?? [],
                sinceDate: nil
            )
            if let data = try? JSONEncoder().encode(built) {
                UserDefaults.standard.set(data, forKey: DailyBriefingDefaults.persistedPayloadKey)
            }
            NotificationCenter.default.post(name: .briefingPayloadDidPersist, object: nil)
            await MainActor.run {
                dailyBriefingPayload = built
                isBriefGenerating = false
                FeatureRefreshCenter.shared.finished(.brief, at: built.generatedAt)
            }
        }
    }
}

// MARK: - Shared section title

private func MacDashboardSectionTitle(_ text: String) -> some View {
    Text(text)
        .font(.subheadline.weight(.semibold))
        .foregroundStyle(MacAppTheme.secondaryText)
}

// MARK: - Mac card shell

struct MacDashboardCard<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        content()
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(MacAppTheme.secondaryBackground)
            .clipShape(RoundedRectangle(cornerRadius: MacAppTheme.cornerRadiusSmall))
            .overlay(
                RoundedRectangle(cornerRadius: MacAppTheme.cornerRadiusSmall)
                    .stroke(Color.white.opacity(0.09), lineWidth: 1)
            )
    }
}

// MARK: - Mac card header

struct MacCardHeader: View {
    let icon: String
    let title: String
    var count: Int? = nil
    var trailing: AnyView? = nil

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: icon)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(MacAppTheme.accent)
            Text(title)
                .font(.system(size: 10, weight: .semibold))
                .tracking(0.4)
                .foregroundStyle(MacAppTheme.secondaryText)
            if let count, count > 0 {
                Text("\(count)")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.black)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 1.5)
                    .background(MacAppTheme.accent)
                    .clipShape(Capsule())
            }
            Spacer()
            if let trailing { trailing }
        }
    }
}

// MARK: - Mac empty state

private struct MacCardEmptyState: View {
    let icon: String
    let title: String
    let subtitle: String

    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: icon)
                .font(.system(size: 22))
                .foregroundStyle(MacAppTheme.secondaryText.opacity(0.3))
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(MacAppTheme.secondaryText.opacity(0.6))
            Text(subtitle)
                .font(.caption)
                .foregroundStyle(MacAppTheme.secondaryText.opacity(0.4))
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
    }
}

// MARK: - Daily Brief Card

private struct MacDailyBriefCard: View {
    let payload: DailyBriefingPayload?
    let briefCapability: AIGenerationCapability
    let isGenerating: Bool
    let onRefresh: () -> Void
    let onOpenBrief: (() -> Void)?
    let onOpenLLMSettings: () -> Void

    var body: some View {
        MacDashboardCard {
            VStack(alignment: .leading, spacing: 8) {
                MacCardHeader(
                    icon: "sparkles",
                    title: "DAILY BRIEF",
                    count: payload?.items.count,
                    trailing: AnyView(refreshButton)
                )

                Divider().opacity(0.15)

                briefContent
                    .animation(.easeOut(duration: 0.2), value: payload == nil)
            }
        }
    }

    @ViewBuilder
    private var refreshButton: some View {
        Button {
            onRefresh()
        } label: {
            if isGenerating {
                ProgressView()
                    .scaleEffect(0.6)
                    .controlSize(.mini)
                    .frame(width: 16, height: 16)
            } else {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(briefCapability.allowsGeneration ? MacAppTheme.accent : MacAppTheme.secondaryText.opacity(0.3))
            }
        }
        .buttonStyle(.plain)
        .disabled(isGenerating || !briefCapability.allowsGeneration)
        .help(briefCapability.allowsGeneration ? "Regenerate brief" : briefCapability.upsellSubtitle)
        .animation(.easeOut(duration: 0.15), value: isGenerating)
    }

    @ViewBuilder
    private var briefContent: some View {
        if !briefCapability.allowsGeneration, payload == nil {
            HStack(alignment: .center, spacing: 12) {
                Image(systemName: briefCapability == .onDeviceUnavailable ? "apple.intelligence" : "lock.fill")
                    .font(.system(size: 18))
                    .foregroundStyle(MacAppTheme.secondaryText.opacity(0.45))
                    .frame(width: 28)

                VStack(alignment: .leading, spacing: 2) {
                    Text(briefCapability.upsellTitle)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(MacAppTheme.primaryText)
                    Text(briefCapability.upsellSubtitle)
                        .font(.caption)
                        .foregroundStyle(MacAppTheme.secondaryText)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Button(briefCapability.upsellActionTitle) {
                    onOpenLLMSettings()
                }
                .buttonStyle(.borderedProminent)
                .tint(MacAppTheme.accent)
                .controlSize(.small)
            }
            .padding(.vertical, 4)
        } else if let payload {
            Button {
                onOpenBrief?()
            } label: {
                VStack(alignment: .leading, spacing: 6) {
                    Text(payload.introText)
                        .font(.caption)
                        .foregroundStyle(MacAppTheme.secondaryText)
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    let items = Array(payload.items.prefix(2))
                    if !items.isEmpty {
                        VStack(alignment: .leading, spacing: 3) {
                            ForEach(items) { item in
                                HStack(alignment: .top, spacing: 5) {
                                    Image(systemName: item.section.iconName)
                                        .font(.system(size: 9))
                                        .foregroundStyle(MacAppTheme.accent)
                                        .padding(.top, 1)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(item.subject)
                                            .font(.caption)
                                            .foregroundStyle(MacAppTheme.primaryText)
                                            .lineLimit(1)
                                        if let summary = item.summary, !summary.isEmpty {
                                            Text(summary)
                                                .font(.system(size: 10))
                                                .foregroundStyle(MacAppTheme.secondaryText)
                                                .lineLimit(1)
                                        }
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                }
                            }
                        }
                    }

                    HStack {
                        Spacer()
                        Text("View full brief")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(MacAppTheme.accent)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 9))
                            .foregroundStyle(MacAppTheme.accent)
                    }
                }
            }
            .buttonStyle(.plain)
            .cursor(.pointingHand)
        } else {
            Button {
                onOpenBrief?()
            } label: {
                MacCardEmptyState(
                    icon: "sparkles",
                    title: "No brief yet",
                    subtitle: "Click to navigate to Brief or use refresh"
                )
            }
            .buttonStyle(.plain)
            .cursor(.pointingHand)
        }
    }
}

// MARK: - Account Updates Card

private struct MacAccountUpdatesCard: View {
    let unreadCount: Int
    let starredCount: Int
    let onCatchUp: (() -> Void)?
    let onViewMore: (() -> Void)?

    var body: some View {
        MacDashboardCard {
            VStack(alignment: .leading, spacing: 8) {
                MacCardHeader(icon: "envelope", title: "ACCOUNT UPDATES")

                Divider().opacity(0.15)

                HStack(spacing: 8) {
                    MacStatPill(label: "Unread", count: unreadCount, filled: true)
                    MacStatPill(label: "Saved", count: starredCount, filled: false)
                    Spacer()
                }

                Divider().opacity(0.1)

                HStack(spacing: 8) {
                    if let onCatchUp {
                        Button("Catch Up") { onCatchUp() }
                            .buttonStyle(.borderedProminent)
                            .tint(MacAppTheme.accent)
                            .controlSize(.small)
                    }
                    if let onViewMore {
                        Button("View More") { onViewMore() }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                    }
                    Spacer()
                }
            }
        }
    }
}

private struct MacStatPill: View {
    let label: String
    let count: Int
    let filled: Bool

    var body: some View {
        HStack(spacing: 4) {
            Text("\(count)")
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(filled ? .black : MacAppTheme.primaryText)
            Text(label)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(filled ? Color.black.opacity(0.7) : MacAppTheme.secondaryText)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(filled ? MacAppTheme.accent : Color.white.opacity(0.07))
        .clipShape(Capsule())
        .overlay(Capsule().stroke(filled ? Color.clear : Color.white.opacity(0.12), lineWidth: 1))
    }
}

// MARK: - Stories Feed Card

private struct MacStoriesFeedCard: View {
    let stories: [InsightCard]
    let onViewAll: (() -> Void)?

    var body: some View {
        MacDashboardCard {
            VStack(alignment: .leading, spacing: 8) {
                MacCardHeader(
                    icon: "rectangle.stack.fill",
                    title: "FEED",
                    count: stories.isEmpty ? nil : stories.count
                )

                Divider().opacity(0.15)

                storiesContent
            }
        }
    }

    @ViewBuilder
    private var storiesContent: some View {
        if stories.isEmpty {
            MacCardEmptyState(
                icon: "rectangle.stack",
                title: "Your Feed is empty",
                subtitle: "Newsletter summaries appear here as they're processed"
            )
        } else {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(stories.enumerated()), id: \.element.id) { idx, story in
                    MacStoryPreviewRow(story: story)
                    if idx < stories.count - 1 {
                        Divider().opacity(0.1).padding(.leading, 34)
                    }
                }

                if let onViewAll {
                    Button {
                        onViewAll()
                    } label: {
                        HStack(spacing: 3) {
                            Spacer()
                            Text("View full Feed")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(MacAppTheme.accent)
                            Image(systemName: "chevron.right")
                                .font(.system(size: 9))
                                .foregroundStyle(MacAppTheme.accent)
                        }
                        .padding(.top, 6)
                    }
                    .buttonStyle(.plain)
                    .cursor(.pointingHand)
                }
            }
        }
    }
}

private struct MacStoryPreviewRow: View {
    let story: InsightCard

    private var initial: String {
        String((story.senderName ?? story.sender).first.map(String.init)?.uppercased() ?? "?")
    }

    private var senderDisplay: String {
        story.senderName?.isEmpty == false ? story.senderName! : story.sender
    }

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            ZStack {
                Circle()
                    .fill(MacAppTheme.accent.opacity(0.14))
                    .frame(width: 24, height: 24)
                Text(initial)
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(MacAppTheme.accent)
            }

            VStack(alignment: .leading, spacing: 1) {
                Text(senderDisplay)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(MacAppTheme.secondaryText)
                    .lineLimit(1)
                Text(story.subject)
                    .font(.caption)
                    .foregroundStyle(MacAppTheme.primaryText)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Image(systemName: "chevron.right")
                .font(.system(size: 9))
                .foregroundStyle(MacAppTheme.secondaryText.opacity(0.3))
        }
        .padding(.vertical, 5)
    }
}

// MARK: - Account section (kept from original)

private struct MacDashboardAccountSection: View {
    let account: EmailAccount
    let unread: Int
    let starred: Int
    let total: Int
    let unreadSenderCount: Int
    var onViewMore: (() -> Void)?
    var onCatchUp: (() -> Void)?

    @State private var isMarkingAllRead = false
    @State private var showMarkAllReadConfirm = false
    @State private var markAllReadError: String?

    private var summaryLine: String {
        ["\(unread) unread", "\(starred) starred", "\(total) total"].joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(account.email)
                .font(.body.weight(.semibold))
                .foregroundStyle(MacAppTheme.primaryText)
                .lineLimit(1)

            Text(summaryLine)
                .font(.subheadline)
                .foregroundStyle(MacAppTheme.secondaryText)

            if unreadSenderCount > 0 {
                Text("\(unreadSenderCount) senders with unread")
                    .font(.caption)
                    .foregroundStyle(MacAppTheme.secondaryText.opacity(0.85))
            }

            HStack(spacing: 12) {
                if let onViewMore {
                    Button("View more") { onViewMore() }
                        .buttonStyle(.borderedProminent)
                        .tint(MacAppTheme.accent)
                        .controlSize(.small)
                }

                if let onCatchUp, unread > 0 {
                    Button {
                        onCatchUp()
                    } label: {
                        Label("Catch up", systemImage: "bolt.fill")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                if unread > 0 {
                    Button {
                        showMarkAllReadConfirm = true
                    } label: {
                        if isMarkingAllRead {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Label("Mark all as read", systemImage: "envelope.open")
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(isMarkingAllRead)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(MacAppTheme.secondaryBackground)
        .clipShape(RoundedRectangle(cornerRadius: MacAppTheme.cornerRadiusSmall))
        .confirmationDialog(
            "Mark all as read?",
            isPresented: $showMarkAllReadConfirm,
            titleVisibility: .visible
        ) {
            Button("Mark all as read", role: .destructive) {
                Task { await markAllAsRead() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Unread messages in \(account.email) will be marked as read. Spam and trash stay unchanged.")
        }
        .alert(
            "Couldn't mark mail as read",
            isPresented: Binding(
                get: { markAllReadError != nil },
                set: { if !$0 { markAllReadError = nil } }
            )
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(markAllReadError ?? "")
        }
    }

    private func markAllAsRead() async {
        guard !isMarkingAllRead else { return }
        isMarkingAllRead = true
        defer { isMarkingAllRead = false }
        do {
            try await DashboardDataManager.shared.markEntireAccountAsRead(accountEmail: account.email)
        } catch {
            markAllReadError = error.localizedDescription
        }
    }
}


// MARK: - Cursor helper

private extension View {
    func cursor(_ cursor: NSCursor) -> some View {
        self.onHover { inside in
            if inside { cursor.push() } else { NSCursor.pop() }
        }
    }
}
