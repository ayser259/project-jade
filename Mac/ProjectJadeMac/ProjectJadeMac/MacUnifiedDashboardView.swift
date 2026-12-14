//
//  MacUnifiedDashboardView.swift
//  ProjectJadeMac
//
//  Dashboard: header + Catch Up, Daily Brief and Feed in the main column,
//  brief sections, inboxes and inbox activity in the side column.
//  Every colour comes from the active palette (`appThemePalette`).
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
    @State private var feed: DashboardFeedSnapshot = .empty
    @State private var feedFilter: DashboardFeedFilter = .new
    @State private var briefCapability: AIGenerationCapability = .onDeviceUnavailable
    @State private var isBriefGenerating = false
    @ObservedObject private var featureFlags = FeatureFlagsStore.shared
    /// Shared progress, so a run started by the daily auto-run, the sidebar or the Brief/Feed tabs shows here too.
    @ObservedObject private var refreshCenter = FeatureRefreshCenter.shared

    private static let sideColumnWidth: CGFloat = 400
    private static let mainColumnMinWidth: CGFloat = 520
    private static let maxFeedCards = 6

    private var palette: AppThemePalette { appearanceSettings.resolvedPalette }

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

    private var isBriefBusy: Bool {
        isBriefGenerating || refreshCenter.inFlight.contains(.brief)
    }

    private var isFeedBusy: Bool {
        refreshCenter.inFlight.contains(.stories)
    }

    private var totalStarred: Int {
        snapshot?.starredEmails.count ?? 0
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                headerSection

                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: 20) {
                        mainColumn
                            .frame(minWidth: Self.mainColumnMinWidth, idealWidth: Self.mainColumnMinWidth, maxWidth: .infinity)
                        sideColumn
                            .frame(width: Self.sideColumnWidth)
                    }
                    VStack(alignment: .leading, spacing: 20) {
                        mainColumn
                        sideColumn
                    }
                }
            }
            .padding(28)
            .frame(maxWidth: 1440, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(palette.primaryBackground)
        .tint(palette.accent)
        .appThemePalette(palette)
        .navigationTitle("Dashboard")
        .task {
            await loadWidgetData()
        }
        .onChange(of: snapshot?.timestamp) { _, _ in
            Task { await loadFeed() }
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
        .onReceive(NotificationCenter.default.publisher(for: .feedStateDidChangeFromCloud)) { _ in
            Task { await loadFeed() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .feedStoriesDidUpdate)) { _ in
            Task { await loadFeed() }
        }
    }

    // MARK: - Header

    private var headerSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            DashboardHeader(
                name: firstName ?? "Welcome back",
                summary: DashboardFormatting.summaryLine(
                    unread: totalUnread,
                    inboxCount: snapshot?.accounts.count ?? 0,
                    saved: totalStarred
                )
            ) {
                if let onOpenCatchUp {
                    Button {
                        onOpenCatchUp(nil)
                    } label: {
                        DashboardPrimaryButtonLabel("Catch Up", systemImage: "bolt.fill", height: 40)
                    }
                    .buttonStyle(.plain)
                    .cursor(.pointingHand)
                    .help("Catch up on unread mail across all inboxes")
                }
            }

            if isRefreshing || refreshMessage != nil {
                HStack(spacing: 6) {
                    if isRefreshing {
                        ProgressView()
                            .controlSize(.mini)
                            .tint(palette.accent)
                    }
                    Text(refreshMessage ?? "Refreshing…")
                        .font(.caption)
                        .foregroundStyle(palette.dashboardTertiaryText)
                }
            }
        }
    }

    // MARK: - Main column

    private var mainColumn: some View {
        VStack(alignment: .leading, spacing: 20) {
            MacDailyBriefCard(
                payload: dailyBriefingPayload,
                briefCapability: briefCapability,
                isGenerating: isBriefBusy,
                onRefresh: { refreshBrief() },
                onOpenBrief: onOpenBrief,
                onOpenLLMSettings: { onOpenLLMSettings?() }
            )

            if featureFlags.showsStories {
                feedSection
            }
        }
    }

    private var visibleStories: [InsightCard] {
        Array(feed.stories(for: feedFilter).prefix(Self.maxFeedCards))
    }

    private var feedSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            DashboardSectionTitle(
                "Feed",
                systemImage: "rectangle.stack.fill",
                count: feed.totalNewCount
            ) {
                HStack(spacing: 12) {
                    if isFeedBusy {
                        DashboardBusyLabel("Updating feed…")
                    }
                    DashboardSegmentedControl(
                        selection: $feedFilter,
                        options: DashboardFeedFilter.allCases.map { ($0, $0.rawValue) }
                    )
                    .fixedSize()
                    if let onOpenStories {
                        Button(action: onOpenStories) {
                            DashboardLinkLabel("View full Feed")
                        }
                        .buttonStyle(.plain)
                        .cursor(.pointingHand)
                    }
                }
            }

            let stories = visibleStories
            if stories.isEmpty, isFeedBusy, feedFilter == .new {
                Grid(horizontalSpacing: 12, verticalSpacing: 12) {
                    GridRow {
                        DashboardStorySkeletonCard()
                        DashboardStorySkeletonCard()
                    }
                    GridRow {
                        DashboardStorySkeletonCard()
                        DashboardStorySkeletonCard()
                    }
                }
            } else if stories.isEmpty {
                MacCardEmptyState(
                    icon: feedFilter == .new ? "rectangle.stack" : "bookmark",
                    title: feedFilter == .new ? "Your Feed is empty" : "Nothing saved yet",
                    subtitle: feedFilter == .new
                        ? "Newsletter summaries appear here as they're processed"
                        : "Save stories to keep them here"
                )
                .dashboardCard()
            } else {
                storyGrid(stories)

                let remaining = feed.remainingCount(afterShowing: stories.count, filter: feedFilter)
                if let onOpenStories {
                    Button(action: onOpenStories) {
                        DashboardWideButtonLabel(
                            remaining > 0
                                ? "Continue in Feed · \(remaining) more \(remaining == 1 ? "story" : "stories")"
                                : "Continue in Feed"
                        )
                    }
                    .buttonStyle(.plain)
                    .cursor(.pointingHand)
                }
            }
        }
    }

    private func storyGrid(_ stories: [InsightCard]) -> some View {
        let rows: [[InsightCard]] = stride(from: 0, to: stories.count, by: 2).map {
            Array(stories[$0..<min($0 + 2, stories.count)])
        }
        return Grid(horizontalSpacing: 12, verticalSpacing: 12) {
            ForEach(rows.indices, id: \.self) { rowIndex in
                GridRow {
                    ForEach(rows[rowIndex]) { story in
                        storyCard(story)
                    }
                    if rows[rowIndex].count == 1 {
                        Color.clear
                    }
                }
            }
        }
    }

    private func storyCard(_ story: InsightCard) -> some View {
        let isBookmarked = feed.bookmarkedIds.contains(story.id)
        return DashboardStoryCard(
            story: story,
            receivedAt: DashboardFeedActions.receivedAt(for: story, in: snapshot?.allEmails ?? []),
            isUnread: feedFilter == .new,
            isBookmarked: isBookmarked,
            onToggleBookmark: {
                Task {
                    await DashboardFeedActions.toggleBookmark(story, isBookmarked: isBookmarked)
                    await loadFeed()
                }
            },
            onMarkRead: feedFilter == .new ? {
                Task {
                    await DashboardFeedActions.markRead(story)
                    await loadFeed()
                }
            } : nil
        )
        .onTapGesture { onOpenStories?() }
        .accessibilityAddTraits(.isButton)
        .cursor(.pointingHand)
    }

    // MARK: - Side column

    private var sideColumn: some View {
        VStack(alignment: .leading, spacing: 20) {
            if let payload = dailyBriefingPayload {
                ForEach(dashboardBriefSections(payload)) { section in
                    MacBriefSectionCard(section: section, onOpenBrief: onOpenBrief)
                }
            }

            inboxesCard

            MacInboxMetricsCard()
        }
    }

    private func dashboardBriefSections(_ payload: DailyBriefingPayload) -> [DailyBriefingSection] {
        [BriefingSectionKind.urgentToday, .criticalReminders].compactMap { kind in
            payload.sections.first { $0.kind == kind && !$0.items.isEmpty }
        }
    }

    private var inboxesCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            DashboardSectionTitle("Inboxes", systemImage: "tray.2.fill", count: snapshot?.accounts.count)

            if let snapshot, !snapshot.accounts.isEmpty {
                VStack(spacing: 0) {
                    ForEach(Array(snapshot.accounts.enumerated()), id: \.element.id) { index, account in
                        if index > 0 {
                            Rectangle().fill(palette.dashboardDivider).frame(height: 1)
                        }
                        MacDashboardInboxRow(
                            account: account,
                            displayName: displayName(for: account),
                            unread: unreadCount(for: account, snapshot: snapshot),
                            starred: starredCount(for: account, snapshot: snapshot),
                            unreadSenderCount: unreadSenderCount(for: account, snapshot: snapshot),
                            onOpen: onOpenMailbox.map { open in { open(account.email) } },
                            onCatchUp: onOpenCatchUp.map { open in { open(account) } }
                        )
                    }
                }
            } else {
                Text("No accounts loaded — refresh your mailbox.")
                    .font(.system(size: 13))
                    .foregroundStyle(palette.secondaryText)
                    .padding(.vertical, 8)
            }
        }
        .dashboardCard()
    }

    private func displayName(for account: EmailAccount) -> String? {
        guard let name = authManager.accounts
            .first(where: { $0.email.lowercased() == account.email.lowercased() })?
            .name, !name.isEmpty else { return nil }
        return name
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
        await loadFeed()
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

    private func loadFeed() async {
        let loaded = await DashboardFeedSnapshot.load()
        await MainActor.run { feed = loaded }
    }

    private func refreshBrief() {
        Task {
            guard briefCapability.allowsGeneration, !isBriefBusy else { return }
            isBriefGenerating = true
            let built = await DailyBriefGeneration.generate(from: snapshot?.allEmails ?? [], explicit: true)
            dailyBriefingPayload = built
            isBriefGenerating = false
        }
    }
}

// MARK: - Empty state

private struct MacCardEmptyState: View {
    @Environment(\.appThemePalette) private var palette
    let icon: String
    let title: String
    let subtitle: String

    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: icon)
                .font(.system(size: 22))
                .foregroundStyle(palette.dashboardTertiaryText)
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(palette.secondaryText)
            Text(subtitle)
                .font(.system(size: 12))
                .foregroundStyle(palette.dashboardTertiaryText)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
    }
}

// MARK: - Daily Brief Card

private struct MacDailyBriefCard: View {
    @Environment(\.appThemePalette) private var palette
    let payload: DailyBriefingPayload?
    let briefCapability: AIGenerationCapability
    let isGenerating: Bool
    let onRefresh: () -> Void
    let onOpenBrief: (() -> Void)?
    let onOpenLLMSettings: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center, spacing: 8) {
                DashboardSectionTitle("Daily Brief", systemImage: "sparkles")
                    .fixedSize()
                if let payload {
                    Text(DashboardFormatting.briefUpdated(payload.generatedAt))
                        .font(.system(size: 12))
                        .foregroundStyle(palette.dashboardTertiaryText)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                if let onOpenBrief, payload != nil, !isGenerating {
                    Button(action: onOpenBrief) {
                        DashboardLinkLabel("Open full brief")
                    }
                    .buttonStyle(.plain)
                    .cursor(.pointingHand)
                }
                if isGenerating {
                    DashboardBusyLabel("Generating brief…")
                } else {
                    refreshButton
                }
            }

            briefContent
                .animation(.easeOut(duration: 0.2), value: payload == nil)
        }
        .dashboardCard(padding: 20)
    }

    private var refreshButton: some View {
        Button {
            onRefresh()
        } label: {
            if isGenerating {
                ProgressView()
                    .controlSize(.mini)
                    .tint(palette.accent)
                    .frame(width: 26, height: 26)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous).fill(palette.dashboardChip)
                    )
            } else {
                DashboardIconButtonLabel("arrow.clockwise", size: 26, tinted: briefCapability.allowsGeneration)
                    .opacity(briefCapability.allowsGeneration ? 1 : 0.4)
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
                    .foregroundStyle(palette.dashboardTertiaryText)
                    .frame(width: 28)

                VStack(alignment: .leading, spacing: 2) {
                    Text(briefCapability.upsellTitle)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(palette.primaryText)
                    Text(briefCapability.upsellSubtitle)
                        .font(.system(size: 12))
                        .foregroundStyle(palette.secondaryText)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Button(action: onOpenLLMSettings) {
                    DashboardPrimaryButtonLabel(briefCapability.upsellActionTitle, height: 30)
                }
                .buttonStyle(.plain)
                .cursor(.pointingHand)
            }
        } else if let payload {
            Button {
                onOpenBrief?()
            } label: {
                Text(payload.introText)
                    .font(.system(size: 20, weight: .medium))
                    .foregroundStyle(palette.primaryText)
                    .lineSpacing(3)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .cursor(.pointingHand)
        } else if isGenerating {
            DashboardSkeletonParagraph(lines: 3, lineHeight: 16)
                .padding(.vertical, 4)
        } else {
            Button {
                onOpenBrief?()
            } label: {
                MacCardEmptyState(
                    icon: "sparkles",
                    title: "No brief yet",
                    subtitle: "Click to open Brief, or use refresh"
                )
            }
            .buttonStyle(.plain)
            .cursor(.pointingHand)
        }
    }
}

// MARK: - Brief section card (Needs your reply / Deadlines & appointments)

private struct MacBriefSectionCard: View {
    @Environment(\.appThemePalette) private var palette
    let section: DailyBriefingSection
    let onOpenBrief: (() -> Void)?

    private static let maxRows = 4

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            DashboardSectionTitle(
                section.kind.defaultTitle,
                systemImage: section.kind.iconName,
                count: section.items.count
            )
            .padding(.bottom, 2)

            ForEach(Array(section.items.prefix(Self.maxRows).enumerated()), id: \.element.id) { index, item in
                if index > 0 {
                    Rectangle().fill(palette.dashboardDivider).frame(height: 1)
                }
                // Opens the underlying email, same as tapping the item in the Brief tab.
                NavigationLink(value: item.emailId) {
                    DashboardBriefItemRow(
                        item: item,
                        isMostUrgent: index == 0,
                        actionTitle: section.kind.dashboardActionTitle,
                        filledAction: index == 0
                    )
                }
                .buttonStyle(.plain)
                .cursor(.pointingHand)
            }

            let remaining = section.items.count - Self.maxRows
            if remaining > 0, let onOpenBrief {
                Button(action: onOpenBrief) {
                    DashboardLinkLabel("\(remaining) more in Brief")
                }
                .buttonStyle(.plain)
                .cursor(.pointingHand)
                .padding(.top, 4)
            }
        }
        .dashboardCard()
    }
}

// MARK: - Inbox row

private struct MacDashboardInboxRow: View {
    @Environment(\.appThemePalette) private var palette
    let account: EmailAccount
    let displayName: String?
    let unread: Int
    let starred: Int
    let unreadSenderCount: Int
    var onOpen: (() -> Void)?
    var onCatchUp: (() -> Void)?

    @State private var isMarkingAllRead = false
    @State private var showMarkAllReadConfirm = false
    @State private var markAllReadError: String?
    @State private var isHovering = false

    /// Small backlogs get the accent pill; big ones stay neutral so the row doesn't shout.
    private var needsAttention: Bool { unread > 0 && unread <= 25 }

    private var caption: String {
        let senders = unreadSenderCount == 1 ? "1 sender waiting" : "\(unreadSenderCount) senders waiting"
        return "\(starred) starred · \(senders)"
    }

    var body: some View {
        HStack(spacing: 10) {
            Button {
                onOpen?()
            } label: {
                HStack(spacing: 10) {
                    DashboardMonogram(displayName ?? account.email, size: 32)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(displayName ?? account.email)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(palette.primaryText)
                            .lineLimit(1)
                        if displayName != nil {
                            Text(account.email)
                                .font(.system(size: 11))
                                .foregroundStyle(palette.secondaryText)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        Text(caption)
                            .font(.system(size: 11))
                            .foregroundStyle(palette.dashboardTertiaryText)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    DashboardUnreadPill(count: unread, highlighted: needsAttention)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .cursor(.pointingHand)
            .help("Open \(account.email)")

            Button {
                onCatchUp?()
            } label: {
                DashboardIconButtonLabel("bolt.fill", size: 30, tinted: unread > 0)
            }
            .buttonStyle(.plain)
            .disabled(onCatchUp == nil || unread == 0)
            .opacity(unread == 0 ? 0.45 : 1)
            .help("Catch up on \(account.email)")

            Button {
                showMarkAllReadConfirm = true
            } label: {
                if isMarkingAllRead {
                    ProgressView()
                        .controlSize(.mini)
                        .tint(palette.accent)
                        .frame(width: 30, height: 30)
                        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(palette.dashboardChip))
                } else {
                    DashboardIconButtonLabel("envelope.open", size: 30)
                }
            }
            .buttonStyle(.plain)
            .disabled(isMarkingAllRead || unread == 0)
            .opacity(unread == 0 ? 0.45 : 1)
            .help("Mark all as read")
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 6)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(isHovering ? palette.dashboardChip.opacity(0.5) : Color.clear)
        )
        .padding(.horizontal, -6)
        .onHover { isHovering = $0 }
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
