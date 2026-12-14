//
//  DashboardWidgets.swift
//  ProjectJade
//
//  Dashboard cards for iPhone and iPad: Daily Brief (with its reply and deadline
//  sections), Feed, Inboxes and the "More" shortcuts. Every colour comes from the
//  active palette (`appThemePalette`) via the shared Dashboard components.
//

import SwiftUI
import ProjectJadeShared

// MARK: - Empty state

private struct DashboardEmptyState: View {
    @Environment(\.appThemePalette) private var palette
    let icon: String
    let title: String
    let subtitle: String

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 24))
                .foregroundStyle(palette.dashboardTertiaryText)
            Text(title)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(palette.secondaryText)
            Text(subtitle)
                .font(.system(size: 13))
                .foregroundStyle(palette.dashboardTertiaryText)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
    }
}

// MARK: - Daily Brief Card

struct DashboardDailyBriefCard: View {
    @Environment(\.appThemePalette) private var palette
    let payload: DailyBriefingPayload?
    let briefCapability: AIGenerationCapability
    let isGenerating: Bool
    let onRefresh: () -> Void
    let onOpenLLMSettings: () -> Void

    private static let maxRowsPerSection = 3

    private var sections: [DailyBriefingSection] {
        guard let payload else { return [] }
        return [BriefingSectionKind.urgentToday, .criticalReminders].compactMap { kind in
            payload.sections.first { $0.kind == kind && !$0.items.isEmpty }
        }
    }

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
                Spacer(minLength: 4)
                if isGenerating {
                    DashboardBusyLabel("Generating brief…")
                        .frame(minHeight: 28)
                } else {
                    refreshButton
                }
            }

            briefContent
                .animation(.easeOut(duration: 0.2), value: payload == nil)
        }
        .dashboardCard()
    }

    private var refreshButton: some View {
        Button(action: onRefresh) {
            Group {
                if isGenerating {
                    ProgressView()
                        .controlSize(.small)
                        .tint(palette.accent)
                        .frame(width: 32, height: 32)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous).fill(palette.dashboardChip)
                        )
                } else {
                    DashboardIconButtonLabel("arrow.clockwise", size: 32, tinted: briefCapability.allowsGeneration)
                        .opacity(briefCapability.allowsGeneration ? 1 : 0.4)
                }
            }
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.vertical, -8)
        .disabled(isGenerating || !briefCapability.allowsGeneration)
        .accessibilityLabel("Regenerate brief")
        .animation(.easeOut(duration: 0.15), value: isGenerating)
    }

    @ViewBuilder
    private var briefContent: some View {
        if !briefCapability.allowsGeneration, payload == nil {
            HStack(alignment: .center, spacing: AppTheme.spacingMedium) {
                Image(systemName: briefCapability == .onDeviceUnavailable ? "apple.intelligence" : "lock.fill")
                    .font(.system(size: 22))
                    .foregroundStyle(palette.dashboardTertiaryText)
                    .frame(width: 36)

                VStack(alignment: .leading, spacing: 2) {
                    Text(briefCapability.upsellTitle)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(palette.primaryText)
                    Text(briefCapability.upsellSubtitle)
                        .font(.system(size: 12))
                        .foregroundStyle(palette.secondaryText)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Button(action: onOpenLLMSettings) {
                    DashboardPrimaryButtonLabel(briefCapability.upsellActionTitle, height: 44)
                }
                .buttonStyle(.plain)
            }
        } else if let payload {
            VStack(alignment: .leading, spacing: 0) {
                NavigationLink(value: "daily_brief") {
                    Text(payload.introText)
                        .font(.system(size: 18, weight: .medium))
                        .foregroundStyle(palette.primaryText)
                        .lineSpacing(2)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                ForEach(sections) { section in
                    briefSection(section)
                        .padding(.top, 16)
                }

                Rectangle().fill(palette.dashboardDivider).frame(height: 1)
                    .padding(.top, 14)

                NavigationLink(value: "daily_brief") {
                    HStack {
                        Text("Open full brief")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(palette.accent)
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(palette.accent)
                    }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.bottom, -8)
            }
        } else if isGenerating {
            DashboardSkeletonParagraph(lines: 3, lineHeight: 15)
                .padding(.vertical, 4)
        } else {
            NavigationLink(value: "daily_brief") {
                DashboardEmptyState(
                    icon: "sparkles",
                    title: "No brief yet",
                    subtitle: "Tap to open Brief, or use refresh"
                )
            }
            .buttonStyle(.plain)
        }
    }

    private func briefSection(_ section: DailyBriefingSection) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Text(section.kind.defaultTitle.uppercased())
                    .font(.system(size: 11, weight: .bold))
                    .tracking(1)
                    .foregroundStyle(palette.dashboardTertiaryText)
                DashboardCountBadge(count: section.items.count, prominent: false)
            }
            .padding(.bottom, 2)

            ForEach(Array(section.items.prefix(Self.maxRowsPerSection).enumerated()), id: \.element.id) { index, item in
                // Opens the underlying email, same as tapping the item in the Brief tab.
                NavigationLink(value: item.emailId) {
                    DashboardBriefItemRow(
                        item: item,
                        isMostUrgent: index == 0,
                        actionTitle: section.kind.dashboardActionTitle
                    )
                    .frame(minHeight: 44)
                }
                .buttonStyle(.plain)
            }
        }
    }
}

// MARK: - Feed

struct DashboardFeedSection: View {
    @Environment(\.appThemePalette) private var palette
    let feed: DashboardFeedSnapshot
    let isUpdating: Bool
    @Binding var filter: DashboardFeedFilter
    let maxCards: Int
    let columns: Int
    let receivedAt: (InsightCard) -> Date?
    let onOpenFeed: () -> Void
    let onFeedChanged: () async -> Void

    private var visibleStories: [InsightCard] {
        Array(feed.stories(for: filter).prefix(maxCards))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            DashboardSectionTitle("Feed", systemImage: "rectangle.stack.fill", count: feed.totalNewCount) {
                if isUpdating {
                    DashboardBusyLabel(columns > 1 ? "Updating feed…" : "Updating…")
                }
                DashboardSegmentedControl(
                    selection: $filter,
                    options: DashboardFeedFilter.allCases.map { ($0, $0.rawValue) },
                    fontSize: 12
                )
                .fixedSize()
            }

            let stories = visibleStories
            if stories.isEmpty, isUpdating, filter == .new {
                LazyVGrid(
                    columns: Array(repeating: GridItem(.flexible(), spacing: 12, alignment: .top), count: max(columns, 1)),
                    spacing: 12
                ) {
                    ForEach(0..<(columns > 1 ? 4 : 2), id: \.self) { _ in
                        DashboardStorySkeletonCard()
                    }
                }
            } else if stories.isEmpty {
                DashboardEmptyState(
                    icon: filter == .new ? "rectangle.stack" : "bookmark",
                    title: filter == .new ? "Your Feed is empty" : "Nothing saved yet",
                    subtitle: filter == .new
                        ? "Newsletter summaries appear here as they're processed"
                        : "Save stories to keep them here"
                )
                .dashboardCard()
            } else {
                if columns > 1 {
                    LazyVGrid(
                        columns: Array(repeating: GridItem(.flexible(), spacing: 12, alignment: .top), count: columns),
                        spacing: 12
                    ) {
                        ForEach(stories) { storyCard($0) }
                    }
                } else {
                    VStack(spacing: 12) {
                        ForEach(stories) { storyCard($0) }
                    }
                }

                let remaining = feed.remainingCount(afterShowing: stories.count, filter: filter)
                Button(action: onOpenFeed) {
                    DashboardWideButtonLabel(
                        remaining > 0 ? "Continue in Feed · \(remaining) more" : "Continue in Feed"
                    )
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func storyCard(_ story: InsightCard) -> some View {
        let isBookmarked = feed.bookmarkedIds.contains(story.id)
        return DashboardStoryCard(
            story: story,
            receivedAt: receivedAt(story),
            isUnread: filter == .new,
            isBookmarked: isBookmarked,
            summaryLineLimit: 3,
            actionSize: 36,
            onToggleBookmark: {
                Task {
                    await DashboardFeedActions.toggleBookmark(story, isBookmarked: isBookmarked)
                    await onFeedChanged()
                }
            },
            onMarkRead: filter == .new ? {
                Task {
                    await DashboardFeedActions.markRead(story)
                    await onFeedChanged()
                }
            } : nil
        )
        .onTapGesture(perform: onOpenFeed)
        .accessibilityAddTraits(.isButton)
    }
}

// MARK: - Inboxes

struct DashboardInboxesCard: View {
    @Environment(\.appThemePalette) private var palette
    let accounts: [EmailAccount]
    let isLoading: Bool
    let displayName: (EmailAccount) -> String?
    let unread: (EmailAccount) -> Int
    let starred: (EmailAccount) -> Int
    let unreadSenders: (EmailAccount) -> Int
    let health: (EmailAccount) -> AccountHealthStatus?
    let onCatchUp: ((EmailAccount) -> Void)?
    let onRefresh: (EmailAccount) async -> Void
    let onReconnect: (EmailAccount) async -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            DashboardSectionTitle("Inboxes", systemImage: "tray.2.fill", count: accounts.count)
                .padding(.bottom, 4)

            if isLoading && accounts.isEmpty {
                ProgressView()
                    .tint(palette.accent)
                    .frame(maxWidth: .infinity)
                    .padding()
            } else if accounts.isEmpty {
                Text("No accounts connected")
                    .font(.system(size: 14))
                    .foregroundStyle(palette.secondaryText)
                    .padding(.vertical, 8)
            } else {
                ForEach(Array(accounts.enumerated()), id: \.element.id) { index, account in
                    if index > 0 {
                        Rectangle().fill(palette.dashboardDivider).frame(height: 1)
                    }
                    DashboardInboxRow(
                        account: account,
                        displayName: displayName(account),
                        unread: unread(account),
                        starred: starred(account),
                        unreadSenderCount: unreadSenders(account),
                        healthStatus: health(account),
                        onCatchUp: onCatchUp.map { handler in { handler(account) } },
                        onRefresh: { await onRefresh(account) },
                        onReconnect: { await onReconnect(account) }
                    )
                }
            }
        }
        .dashboardCard()
    }
}

private struct DashboardInboxRow: View {
    @Environment(\.appThemePalette) private var palette
    let account: EmailAccount
    let displayName: String?
    let unread: Int
    let starred: Int
    let unreadSenderCount: Int
    let healthStatus: AccountHealthStatus?
    let onCatchUp: (() -> Void)?
    let onRefresh: () async -> Void
    let onReconnect: () async -> Void

    @State private var isMarkingAllRead = false
    @State private var showMarkAllReadConfirm = false
    @State private var markAllReadError: String?
    @State private var isRefreshing = false
    @State private var isReconnecting = false

    /// Small backlogs get the accent pill; big ones stay neutral so the row doesn't shout.
    private var needsAttention: Bool { unread > 0 && unread <= 25 }

    private var caption: String {
        let senders = unreadSenderCount == 1 ? "1 sender waiting" : "\(unreadSenderCount) senders waiting"
        return "\(starred) starred · \(senders)"
    }

    private var problemMessage: String? {
        switch healthStatus {
        case .error(let message): return message.isEmpty ? "Connection error" : message
        case .warning(let message): return message.isEmpty ? "Needs attention" : message
        default: return nil
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                NavigationLink(value: EmailFilter.accountAll(accountEmail: account.email)) {
                    HStack(spacing: 10) {
                        DashboardMonogram(displayName ?? account.email, size: 36)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(displayName ?? account.email)
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(palette.primaryText)
                                .lineLimit(1)
                            if displayName != nil {
                                Text(account.email)
                                    .font(.system(size: 12))
                                    .foregroundStyle(palette.secondaryText)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                            Text(caption)
                                .font(.system(size: 12))
                                .foregroundStyle(palette.dashboardTertiaryText)
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        if isMarkingAllRead || isRefreshing {
                            ProgressView()
                                .controlSize(.small)
                                .tint(palette.accent)
                        } else {
                            DashboardUnreadPill(count: unread, highlighted: needsAttention)
                        }
                    }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                catchUpButton
            }

            if let problemMessage {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(palette.accent)
                    Text(problemMessage)
                        .font(.system(size: 12))
                        .foregroundStyle(palette.secondaryText)
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button {
                        Task {
                            isReconnecting = true
                            await onReconnect()
                            isReconnecting = false
                        }
                    } label: {
                        if isReconnecting {
                            ProgressView().controlSize(.small).tint(palette.accent)
                        } else {
                            DashboardRowActionLabel("Reconnect")
                        }
                    }
                    .buttonStyle(.plain)
                    .frame(minHeight: 44)
                    .disabled(isReconnecting)
                }
                .padding(.leading, 46)
            }
        }
        .padding(.vertical, 6)
        .contextMenu {
            if unread > 0 {
                Button {
                    showMarkAllReadConfirm = true
                } label: {
                    Label("Mark all as read", systemImage: "envelope.open")
                }
            }
            Button {
                Task {
                    isRefreshing = true
                    await onRefresh()
                    isRefreshing = false
                }
            } label: {
                Label("Refresh", systemImage: "arrow.clockwise")
            }
            if problemMessage != nil {
                Button {
                    Task {
                        isReconnecting = true
                        await onReconnect()
                        isReconnecting = false
                    }
                } label: {
                    Label("Reconnect", systemImage: "arrow.triangle.2.circlepath")
                }
            }
        }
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

    @ViewBuilder
    private var catchUpButton: some View {
        let label = DashboardIconButtonLabel("bolt.fill", size: 44, tinted: unread > 0)
        Group {
            if let onCatchUp {
                Button(action: onCatchUp) { label }
            } else {
                NavigationLink(value: "catch_up_\(account.id)") { label }
            }
        }
        .buttonStyle(.plain)
        .disabled(unread == 0)
        .opacity(unread == 0 ? 0.45 : 1)
        .accessibilityLabel("Catch up on \(account.email)")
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

// MARK: - More shortcuts

struct DashboardShortcut: Identifiable {
    let id: String
    let title: String
    let icon: String
    let detail: String?
}

struct DashboardMoreShortcuts: View {
    @Environment(\.appThemePalette) private var palette
    let shortcuts: [DashboardShortcut]

    private let columns = [GridItem(.adaptive(minimum: 96), spacing: 10)]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            DashboardSectionTitle("More", systemImage: "square.grid.2x2.fill")

            LazyVGrid(columns: columns, spacing: 10) {
                ForEach(shortcuts) { shortcut in
                    NavigationLink(value: shortcut.id) {
                        VStack(spacing: 6) {
                            Image(systemName: shortcut.icon)
                                .font(.system(size: 18, weight: .semibold))
                                .foregroundStyle(palette.accent)
                                .frame(height: 22)
                            Text(shortcut.title)
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(palette.primaryText)
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                            Text(shortcut.detail ?? " ")
                                .font(.system(size: 11))
                                .foregroundStyle(palette.dashboardTertiaryText)
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity, minHeight: 80)
                        .background(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(palette.dashboardChip)
                        )
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .dashboardCard()
    }
}
