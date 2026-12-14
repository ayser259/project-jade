//
//  DashboardView.swift
//  ProjectJade
//
//  Main dashboard view after login
//

import SwiftUI
import UIKit
import ProjectJadeShared

struct DashboardView: View {
    @EnvironmentObject var authManager: AuthManager
    @EnvironmentObject private var rootState: AdaptiveRootState
    @Binding var isMenuPresented: Bool
    var onAccountCatchUp: ((EmailAccount) -> Void)? = nil
    @State private var navigationPath = NavigationPath()
    @State private var accounts: [EmailAccount] = []
    @State private var emails: [EmailListItem] = []
    @State private var allEmails: [EmailListItem] = [] // All emails for sender grouping
    @State private var starredEmails: [EmailListItem] = []
    @State private var sentEmails: [EmailListItem] = []
    @State private var labels: [GmailLabel] = []
    @State private var isLoading = false
    @State private var isRefreshing = false
    @State private var lastRefreshTime: Date?
    @StateObject private var progressTracker = RefreshProgressTracker()
    @State private var showProgressModal = false
    @State private var accountHealthStatuses: [String: AccountHealthStatus] = [:] // email -> status
    @State private var dailyBriefingPayload: DailyBriefingPayload?
    @State private var feed: DashboardFeedSnapshot = .empty
    @State private var feedFilter: DashboardFeedFilter = .new
    @State private var briefCapability: AIGenerationCapability = .onDeviceUnavailable
    @State private var isBriefGenerating = false
    /// The launch sync belongs to `loadInitialData`; foreground refresh requests wait until it has run,
    /// so a cold launch syncs once instead of twice.
    @State private var didFinishInitialLoad = false
    @ObservedObject private var featureFlags = FeatureFlagsStore.shared
    @Environment(\.appThemePalette) private var palette
    /// Shared progress, so a run started by the daily auto-run or the Brief/Feed tabs shows here too.
    @ObservedObject private var refreshCenter = FeatureRefreshCenter.shared

    var body: some View {
        NavigationStack(path: $navigationPath) {
            ZStack {
                palette.primaryBackground
                    .ignoresSafeArea()
                
                content
            }
            .navigationDestination(for: EmailFilter.self) { filter in
                switch filter {
                case .accountSenders(let accountEmail):
                    AccountSendersView(accountEmail: accountEmail)
                default:
                    FilteredEmailsView(filter: filter)
                }
            }
            .navigationDestination(for: GmailLabel.self) { label in
                FilteredEmailsView(filter: .category(label: label))
            }
            .navigationDestination(for: Int.self) { emailId in
                EmailDetailView(emailId: emailId)
            }
            .navigationDestination(for: String.self) { destination in
                switch destination {
                case "all_emails":
                    AllEmailsView()
                case "all_unread":
                    MailboxListView(scope: .allUnread)
                case "starred":
                    StarredEmailsView()
                case "sent":
                    SentEmailsView()
                case "catch_up":
                    CatchUpView()
                        .environmentObject(authManager)
                case let catchUpAccount where catchUpAccount.hasPrefix("catch_up_"):
                    if let accountIdString = catchUpAccount.components(separatedBy: "_").last,
                       let accountId = Int(accountIdString),
                       let account = accounts.first(where: { $0.id == accountId }) {
                        CatchUpView(accountId: accountId, accountEmail: account.email)
                            .environmentObject(authManager)
                    } else {
                        CatchUpView()
                            .environmentObject(authManager)
                    }
                case "senders":
                    SendersView()
                case "mailbox_analysis":
                    MailboxInsightsView()
                case "unsubscribe":
                    UnsubscribeManagerView()
                case "insights":
                    NewsletterInsightDeckView(
                        emails: allEmails,
                        onDiveDeeper: { emailId in
                            navigationPath.append(emailId)
                        },
                        onOpenLLMSettings: {
                            navigationPath.append("llm_management")
                        }
                    )
                case "daily_brief":
                    DailyBriefingTabView(
                        allEmails: allEmails,
                        onItemTap: { item in
                            navigationPath.append(item.emailId)
                        },
                        onOpenLLMSettings: {
                            navigationPath.append("llm_management")
                        }
                    )
                case "llm_management":
                    LLMManagementView()
                default:
                    EmptyView()
                }
            }
            .navigationBarTitleDisplayMode(.inline)
        }
        .task {
            await loadInitialData()
        }
        .onReceive(NotificationCenter.default.publisher(for: .cacheCleared)) { _ in
            Task { @MainActor in
                // Clear in-memory state so UI reflects empty cache immediately
                self.accounts = []
                self.emails = []
                self.allEmails = []
                self.starredEmails = []
                self.sentEmails = []
                self.labels = []
                self.lastRefreshTime = nil
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .appShouldRefreshData)) { _ in
            guard didFinishInitialLoad else { return }
            Task {
                await refreshDashboardIfStale()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .accountAdded)) { _ in
            // New account was added, refresh to show it immediately
            Task {
                await AccountInclusionStore.shared.refreshFromConnectedAccounts()
                await refreshDashboard(shouldSync: true)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .llmAPIKeyChanged)) { _ in
            Task {
                await refreshBriefCapability()
                await refreshBriefBadgeFromPersisted()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .claudeAPIKeyChanged)) { _ in
            Task {
                await refreshBriefCapability()
                await refreshBriefBadgeFromPersisted()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .briefingPayloadDidPersist)) { _ in
            Task { await refreshBriefBadgeFromPersisted() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .feedStateDidChangeFromCloud)) { _ in
            Task { await loadFeed() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .feedStoriesDidUpdate)) { _ in
            Task { await loadFeed() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .emailMetadataLoaded)) { notification in
            // CatchUp loaded new email data - update our counts
            let count = notification.userInfo?["count"] as? Int ?? 0
            logInfo("Dashboard received emailMetadataLoaded notification: \(count) emails", category: "Dashboard")
            Task {
                // Reload from cache to get the updated counts
                if let snapshot = await DashboardDataManager.shared.loadCachedSnapshot() {
                    await MainActor.run {
                        applySnapshot(snapshot)
                        logInfo("Dashboard updated from CatchUp data: \(self.emails.count) emails", category: "Dashboard")
                    }
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .starredEmailsUpdated)) { notification in
            // Starred emails were updated - reload from cache
            let count = notification.userInfo?["count"] as? Int ?? 0
            logInfo("Dashboard received starredEmailsUpdated notification: \(count) starred emails", category: "Dashboard")
            Task {
                if let snapshot = await DashboardDataManager.shared.loadCachedSnapshot() {
                    await MainActor.run {
                        applySnapshot(snapshot)
                        logInfo("Dashboard updated starred count: \(self.starredEmails.count)", category: "Dashboard")
                    }
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .dashboardNeedsUpdate)) { _ in
            // Email status changed somewhere - reload from cache to update counters
            logInfo("Dashboard received dashboardNeedsUpdate notification", category: "Dashboard")
            Task {
                if let snapshot = await DashboardDataManager.shared.loadCachedSnapshot() {
                    await MainActor.run {
                        applySnapshot(snapshot)
                        logInfo("Dashboard updated from cache: \(self.allEmails.count) emails, \(self.starredEmails.count) starred", category: "Dashboard")
                    }
                }
            }
        }
        .sheet(isPresented: $showProgressModal) {
            RefreshProgressModal(progressTracker: progressTracker)
        }
    }

    @ViewBuilder
    private var content: some View {
        ScrollView {
            VStack(spacing: 0) {
                // Scrolls away with the content rather than staying pinned (iPhone only).
                topBarSection

                VStack(alignment: .leading, spacing: 20) {
                    headerSection
                        .padding(.top, AppTheme.spacingSmall)

                    if rootState.usesWideChrome {
                        ViewThatFits(in: .horizontal) {
                            HStack(alignment: .top, spacing: 20) {
                                wideMainColumn
                                    .frame(minWidth: 420, idealWidth: 420, maxWidth: .infinity)
                                wideSideColumn
                                    .frame(width: 360)
                            }
                            VStack(alignment: .leading, spacing: 20) {
                                wideMainColumn
                                wideSideColumn
                            }
                        }
                    } else {
                        briefCard
                        if featureFlags.showsStories {
                            feedSection(maxCards: 4, columns: 1)
                        }
                        inboxesCard
                        DashboardInboxActivityCard(chartHeight: 110)
                        moreShortcuts
                    }
                }
                .padding(.horizontal, AppTheme.spacingMedium)
                .padding(.bottom, AppTheme.spacingLarge)
                .frame(maxWidth: 1280)
                .frame(maxWidth: .infinity)
            }
        }
        .refreshable {
            await refreshDashboard(shouldSync: true)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - iPad two-column

    private var wideMainColumn: some View {
        VStack(alignment: .leading, spacing: 20) {
            briefCard
            if featureFlags.showsStories {
                feedSection(maxCards: 6, columns: 2)
            }
        }
    }

    private var wideSideColumn: some View {
        VStack(alignment: .leading, spacing: 20) {
            inboxesCard
            DashboardInboxActivityCard(chartHeight: 110)
            moreShortcuts
        }
    }

    // MARK: - Header

    private var headerSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            DashboardHeader(
                name: firstName ?? "Welcome back",
                summary: DashboardFormatting.summaryLine(
                    unread: unreadCount,
                    inboxCount: accounts.count,
                    saved: starredEmails.count
                ),
                nameSize: rootState.usesWideChrome ? 34 : 30
            ) {
                NavigationLink(value: "catch_up") {
                    DashboardPrimaryButtonLabel("Catch Up", systemImage: "bolt.fill", height: 44)
                }
                .buttonStyle(.plain)
            }

            refreshStatusRow
        }
    }

    /// Last refresh time, manual refresh, and the sync progress sheet.
    private var refreshStatusRow: some View {
        HStack(spacing: 4) {
            if isRefreshing {
                ProgressView()
                    .controlSize(.mini)
                    .tint(palette.accent)
                Text("Refreshing…")
            } else if let lastRefreshTime {
                Text("Updated \(formatLastRefreshTime(lastRefreshTime))")
            } else {
                Text("Not refreshed yet")
            }

            Button {
                Task { @MainActor in
                    guard !isRefreshing else { return }
                    isRefreshing = true
                    progressTracker.reset()
                }
                Task { await refreshDashboard(shouldSync: true) }
            } label: {
                Text("Refresh")
                    .fontWeight(.semibold)
                    .foregroundStyle(palette.accent)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(isRefreshing)

            Button {
                showProgressModal = true
            } label: {
                Image(systemName: "info.circle")
                    .foregroundStyle(palette.accent)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Refresh details")

            Spacer(minLength: 0)
        }
        .font(.system(size: 12))
        .foregroundStyle(palette.dashboardTertiaryText)
        .padding(.vertical, -12)
    }

    @ViewBuilder
    private var topBarSection: some View {
        if !rootState.usesWideChrome {
            MainAppTopBar(center: {
                EmptyView()
            }, onMenuTap: {
                isMenuPresented = true
            })
        }
    }

    // MARK: - Cards

    private var briefCard: some View {
        DashboardDailyBriefCard(
            payload: dailyBriefingPayload,
            briefCapability: briefCapability,
            isGenerating: isBriefGenerating || refreshCenter.inFlight.contains(.brief),
            onRefresh: { refreshBrief() },
            onOpenLLMSettings: {
                navigationPath.append("llm_management")
            }
        )
    }

    private func feedSection(maxCards: Int, columns: Int) -> some View {
        DashboardFeedSection(
            feed: feed,
            isUpdating: refreshCenter.inFlight.contains(.stories),
            filter: $feedFilter,
            maxCards: maxCards,
            columns: columns,
            receivedAt: { DashboardFeedActions.receivedAt(for: $0, in: allEmails) },
            onOpenFeed: { navigationPath.append("insights") },
            onFeedChanged: { await loadFeed() }
        )
    }

    private var inboxesCard: some View {
        DashboardInboxesCard(
            accounts: accounts,
            isLoading: isLoading,
            displayName: { account in
                guard let name = authManager.accounts
                    .first(where: { $0.email.lowercased() == account.email.lowercased() })?
                    .name, !name.isEmpty else { return nil }
                return name
            },
            unread: { getUnreadCount(for: $0) },
            starred: { getStarredCount(for: $0) },
            unreadSenders: { getUnreadSenderCount(for: $0) },
            health: { accountHealthStatuses[$0.email] },
            onCatchUp: onAccountCatchUp,
            onRefresh: { await refreshAccount(accountEmail: $0.email) },
            onReconnect: { await reconnectAccount(accountEmail: $0.email) }
        )
    }

    /// Every destination the old action-button strip offered, so nothing is lost.
    private var moreShortcuts: some View {
        DashboardMoreShortcuts(shortcuts: [
            DashboardShortcut(id: "all_emails", title: "All emails", icon: "envelope", detail: "\(allEmails.count)"),
            DashboardShortcut(id: "all_unread", title: "All unread", icon: "envelope.badge", detail: "\(emails.count)"),
            DashboardShortcut(id: "senders", title: "Senders", icon: "person.2.fill", detail: "\(totalSendersCount)"),
            DashboardShortcut(id: "mailbox_analysis", title: "Analysis", icon: "chart.bar.xaxis", detail: "30 days"),
            DashboardShortcut(id: "unsubscribe", title: "Unsubscribe", icon: "envelope.badge.shield.half.filled", detail: nil),
            DashboardShortcut(id: "starred", title: "Saved", icon: "star.fill", detail: "\(starredEmails.count)"),
            DashboardShortcut(id: "sent", title: "Sent", icon: "paperplane.fill", detail: "\(sentEmails.count)")
        ])
    }

    private func getUnreadCount(for account: EmailAccount) -> Int {
        let local = CatchUpLoadSupport.localUnreadCount(for: account.email, in: emails)
        return CatchUpLoadSupport.displayUnreadCount(
            localNonStarred: local,
            gmailInboxUnread: account.gmail_unread_count
        )
    }
    
    private func getStarredCount(for account: EmailAccount) -> Int {
        starredEmails.filter { $0.account_email.lowercased() == account.email.lowercased() }.count
    }
    
    private func getTotalEmailCount(for account: EmailAccount) -> Int {
        allEmails.filter { $0.account_email.lowercased() == account.email.lowercased() }.count
    }
    
    private func getUnreadSenderCount(for account: EmailAccount) -> Int {
        let unreadAccountEmails = allEmails.filter { $0.account_email.lowercased() == account.email.lowercased() && !$0.is_read && !$0.is_starred }
        let uniqueSenders = Set(unreadAccountEmails.map { $0.sender })
        return uniqueSenders.count
    }
    
    private func getLastRefreshTime(for account: EmailAccount) -> Date? {
        guard let lastSyncString = account.last_sync else { return nil }
        return EmailListItemDisplay.parseReceivedAt(lastSyncString)
    }
    
    private func getHealthStatus(for account: EmailAccount) -> AccountHealthStatus? {
        return accountHealthStatuses[account.email]
    }
    
    private var greeting: String {
        let hour = Calendar.current.component(.hour, from: Date())
        switch hour {
        case 0..<12:
            return "Good morning"
        case 12..<17:
            return "Good afternoon"
        case 17..<21:
            return "Good evening"
        default:
            return "Good night"
        }
    }

    private var firstName: String? {
        guard let fullName = authManager.accounts.first?.name, !fullName.isEmpty else { return nil }
        return fullName.components(separatedBy: " ").first
    }
    
    private func greetingText(for account: GmailAccount) -> String {
        if let name = account.name, !name.isEmpty {
            return "\(greeting), \(name)"
        } else {
            return greeting
        }
    }
    
    private var unreadCount: Int {
        let local = emails.filter { !$0.is_read && !$0.is_starred }.count
        let gmailTotal = accounts.compactMap(\.gmail_unread_count).reduce(0, +)
        return CatchUpLoadSupport.displayUnreadCount(localNonStarred: local, gmailInboxUnread: gmailTotal > 0 ? gmailTotal : nil)
    }
    
    // MARK: - Sender Grouping
    
    // Computed property for total senders count (all unique senders on device)
    private var totalSendersCount: Int {
        let grouped = Dictionary(grouping: allEmails) { email in
            email.sender
        }
        return grouped.count
    }
    
    // Computed property for unread senders count
    private var unreadSendersCount: Int {
        let unreadEmails = allEmails.filter { !$0.is_read && !$0.is_starred }
        let grouped = Dictionary(grouping: unreadEmails) { email in
            email.sender
        }
        return grouped.count
    }
    
    private func formatLastRefreshTime(_ date: Date) -> String {
        let calendar = Calendar.current
        let now = Date()
        
        // If refreshed within the last minute, show "just now"
        if let seconds = calendar.dateComponents([.second], from: date, to: now).second, seconds < 60 {
            return "just now"
        }
        
        // If refreshed today, show time
        if calendar.isDateInToday(date) {
            let timeFormatter = DateFormatter()
            timeFormatter.timeStyle = .short
            return timeFormatter.string(from: date)
        }
        
        // If refreshed yesterday, show "Yesterday"
        if calendar.isDateInYesterday(date) {
            return "Yesterday"
        }
        
        // Otherwise show date
        let dateFormatter = DateFormatter()
        dateFormatter.dateFormat = "MMM d"
        return dateFormatter.string(from: date)
    }
    
    private func loadInitialData() async {
        await AccountInclusionStore.shared.refreshFromConnectedAccounts()
        await refreshBriefBadgeFromPersisted()
        await refreshBriefCapability()
        await loadFeed()

        let cached = await DashboardDataManager.shared.loadCachedSnapshot()
        if let cached {
            await MainActor.run {
                applySnapshot(cached)
                logInfo("Loaded cached snapshot: \(cached.emails.count) emails", category: "Dashboard")
            }
        }

        if DashboardRefreshPolicy.shouldAutoSync(snapshot: cached, now: Date()) {
            logInfo("Initial load - cached mail data stale or missing; syncing with Gmail...", category: "Dashboard")
            await MainActor.run { didFinishInitialLoad = true }
            await refreshDashboard(shouldSync: true)
        } else {
            logInfo("Initial load - using fresh cached mail data (no auto-sync)", category: "Dashboard")
            await MainActor.run { didFinishInitialLoad = true }
        }
    }

    /// Auto-sync only when the dashboard snapshot is missing or past the shared freshness window.
    private func refreshDashboardIfStale() async {
        let cached = await DashboardDataManager.shared.loadCachedSnapshot()
        guard DashboardRefreshPolicy.shouldAutoSync(snapshot: cached, now: Date()) else { return }
        await refreshDashboard(shouldSync: true)
    }
    
    private func refreshDashboard(shouldSync: Bool) async {
        logDebug("DashboardView.refreshDashboard called - shouldSync: \(shouldSync)", category: "Dashboard")
        
        // Check current state
        let (currentlyRefreshing, currentlyLoading) = await MainActor.run {
            return (isRefreshing, isLoading)
        }
        
        // If a sync is requested, always allow it (don't skip)
        // Only skip if we're already syncing
        if shouldSync {
            if currentlyRefreshing {
                logWarning("Skipping sync - already syncing", category: "Dashboard")
                return
            }
            // If just loading (non-sync), we can override it with a sync
        } else {
            // Non-sync request - skip if any refresh is happening
            if currentlyRefreshing || currentlyLoading {
                logWarning("Skipping non-sync refresh - already refreshing", category: "Dashboard")
                return
            }
        }
        
        // Set loading state
        await MainActor.run {
            if shouldSync {
                isRefreshing = true
                isLoading = false // Clear loading if we're now syncing
                progressTracker.reset()
            } else {
                isLoading = true
            }
        }
        
        // Create progress callback
        let progressCallback: DashboardDataManager.ProgressCallback = { stage, status, detail, accountEmail, currentCount, totalCount in
            await MainActor.run {
                self.progressTracker.updateStage(stage, status: status, detail: detail, accountEmail: accountEmail, currentCount: currentCount, totalCount: totalCount)
            }
        }
        
        do {
            if let snapshot = await DashboardDataManager.shared.refreshData(shouldSync: shouldSync, progressCallback: progressCallback) {
                // Get health statuses after refresh
                let healthStatuses = await DashboardDataManager.shared.getAccountHealth()
                logDebug("Received \(healthStatuses.count) health statuses", category: "Dashboard")
                
                await MainActor.run {
                    applySnapshot(snapshot)
                    lastRefreshTime = snapshot.timestamp
                    
                    // Update health statuses
                    for health in healthStatuses {
                        accountHealthStatuses[health.email] = health.status
                        logDebug("Set health for \(health.email): \(health.status)", category: "Health")
                    }
                    
                    logSuccess("Dashboard updated: \(accounts.count) accounts, \(emails.count) emails", category: "Dashboard")
                }

                await refreshBriefBadgeFromPersisted()
                await refreshBriefCapability()
                await loadFeed()
            } else {
                logWarning("refreshData returned nil", category: "Dashboard")
            }
        }
        
        // Always reset loading states when done
        await MainActor.run {
            if shouldSync {
                isRefreshing = false
            }
            isLoading = false
        }
    }
    
    private var hasCachedData: Bool {
        !(accounts.isEmpty && emails.isEmpty && labels.isEmpty && allEmails.isEmpty && starredEmails.isEmpty && sentEmails.isEmpty)
    }
    
    private func applySnapshot(_ snapshot: DashboardDataSnapshot) {
        self.accounts = snapshot.accounts
        self.emails = snapshot.emails
        self.allEmails = snapshot.allEmails
        self.starredEmails = snapshot.starredEmails
        self.sentEmails = snapshot.sentEmails
        self.labels = snapshot.labels
        self.lastRefreshTime = snapshot.timestamp
    }

    private func refreshBriefBadgeFromPersisted() async {
        if case .missingAPIKey = await LLMProviderRouter.shared.briefGenerationCapability() {
            await MainActor.run {
                dailyBriefingPayload = nil
            }
            return
        }
        guard let data = UserDefaults.standard.data(forKey: DailyBriefingDefaults.persistedPayloadKey),
              let payload = try? JSONDecoder().decode(DailyBriefingPayload.self, from: data) else {
            await MainActor.run {
                dailyBriefingPayload = nil
            }
            return
        }
        await MainActor.run {
            dailyBriefingPayload = payload
        }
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
            guard briefCapability.allowsGeneration,
                  !isBriefGenerating,
                  !refreshCenter.inFlight.contains(.brief) else { return }
            isBriefGenerating = true
            let built = await DailyBriefGeneration.generate(from: allEmails, explicit: true)
            dailyBriefingPayload = built
            isBriefGenerating = false
        }
    }

    private func refreshAccount(accountEmail: String) async {
        if let snapshot = await DashboardDataManager.shared.refreshData(forAccountEmail: accountEmail, shouldSync: true) {
            await MainActor.run {
                applySnapshot(snapshot)
                lastRefreshTime = snapshot.timestamp
            }
        }
    }
    
    @MainActor
    private func reconnectAccount(accountEmail: String) async {
        do {
            try await authManager.signInWithGoogle()
            await refreshDashboard(shouldSync: true)
        } catch {
            let message = error.localizedDescription
            accountHealthStatuses[accountEmail] = .error("Reconnect failed: \(message)")
            logError("Reconnect failed for \(accountEmail): \(message)", category: "Auth")
        }
    }
    
    private func disconnectAccount(email: String) {
        authManager.logout(accountEmail: email)
        // Remove from local state
        accounts.removeAll { $0.email == email }
        accountHealthStatuses.removeValue(forKey: email)
        // Clear emails for this account from local state
        allEmails.removeAll { $0.account_email == email }
        emails.removeAll { $0.account_email == email }
        starredEmails.removeAll { $0.account_email == email }
    }
}

#Preview {
    DashboardView(isMenuPresented: .constant(false))
        .environmentObject(AuthManager())
        .environmentObject(AdaptiveRootState())
}
