//
//  iPadMailTabView.swift
//  ProjectJade
//
//  Wide iPad mail: NavigationSplitView with tools/mailboxes sidebar, thread list, detail.
//

import SwiftUI
import ProjectJadeShared

struct iPadMailTabView: View {
    @EnvironmentObject private var authManager: AuthManager
    @EnvironmentObject private var rootState: AdaptiveRootState
    @EnvironmentObject private var appearanceSettings: AppearanceSettingsStore

    @State private var snapshot: DashboardDataSnapshot?
    @State private var isRefreshing = false
    @State private var showLLMSettings = false
    @ObservedObject private var featureFlags = FeatureFlagsStore.shared
    @ObservedObject private var refreshCenter = FeatureRefreshCenter.shared
    @State private var inboxCatchUpAccount: InboxCatchUpSession?
    @State private var dashboardCatchUpAccount: InboxCatchUpSession?

    private var unreadCount: Int {
        snapshot?.emails.count ?? 0
    }

    var body: some View {
        NavigationSplitView {
            mailSidebar
                .navigationSplitViewColumnWidth(min: 220, ideal: 250, max: 300)
        } detail: {
            HStack(spacing: 0) {
                if case .mailbox = rootState.mailSidebarSelection, inboxCatchUpAccount == nil {
                    NavigationStack {
                        iPadMailboxListColumn(
                            scope: mailboxScope,
                            snapshot: snapshot,
                            selectedThreadId: $rootState.selectedThreadId,
                            selectedThread: $rootState.selectedThread,
                            onCatchUp: { accountId, accountEmail in
                                inboxCatchUpAccount = InboxCatchUpSession(
                                    accountId: accountId,
                                    accountEmail: accountEmail
                                )
                                rootState.resetMailSelection()
                            }
                        )
                    }
                    .frame(minWidth: 280, idealWidth: 320, maxWidth: 400)
                    .background(AppTheme.secondaryBackground)

                    Divider()
                        .background(appearanceSettings.resolvedPalette.accent.opacity(0.25))
                }

                NavigationStack(path: $rootState.mailNavigationPath) {
                    mailDetailContent
                        .navigationDestination(for: Int.self) { emailId in
                            EmailDetailView(emailId: emailId)
                        }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .tint(appearanceSettings.resolvedPalette.accent)
        .background(AppTheme.primaryBackground)
        .task {
            await loadSnapshot()
        }
        .onReceive(NotificationCenter.default.publisher(for: .dashboardNeedsUpdate)) { _ in
            Task { await loadSnapshot() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .appShouldRefreshData)) { _ in
            Task { await refreshMailboxIfStale() }
        }
        .onChange(of: rootState.mailSidebarSelection) { _, _ in
            inboxCatchUpAccount = nil
            dashboardCatchUpAccount = nil
        }
        .sheet(isPresented: $showLLMSettings) {
            NavigationStack {
                LLMManagementView()
                    .primaryBackground()
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { showLLMSettings = false }
                                .textButton()
                        }
                    }
            }
        }
    }

    private var mailboxScope: MailboxScope {
        if case .mailbox(let scope) = rootState.mailSidebarSelection {
            return scope
        }
        return .all
    }

    // MARK: - Sidebar

    /// Unread mail in the snapshot for one account; these add up to the All Unread badge.
    private func unreadCount(forAccount email: String) -> Int {
        guard let emails = snapshot?.emails else { return 0 }
        return emails.reduce(0) { total, item in
            item.account_email.caseInsensitiveCompare(email) == .orderedSame ? total + 1 : total
        }
    }

    private var mailSidebar: some View {
        List {
            let visibleTools = AdaptiveRootState.MailTool.allCases.filter(isToolVisible)
            if !visibleTools.isEmpty {
            Section("Tools") {
                ForEach(visibleTools) { tool in
                    iPadSidebarRow(
                        title: tool.title,
                        systemImage: tool.systemImage,
                        accessibilityIdentifier: "ipad_sidebar_tool_\(tool.rawValue)",
                        isSelected: rootState.mailSidebarSelection == .tool(tool)
                    ) {
                        rootState.selectMailSidebar(.tool(tool))
                    }
                }
            }
            }

            Section {
                iPadSidebarRow(
                    title: "All Emails",
                    systemImage: "tray.2",
                    isSelected: rootState.mailSidebarSelection == .mailbox(.all)
                ) {
                    rootState.selectMailSidebar(.mailbox(.all))
                }
                iPadSidebarRow(
                    title: "All Unread",
                    systemImage: "envelope.badge",
                    badge: unreadCount > 0 ? unreadCount : nil,
                    isSelected: rootState.mailSidebarSelection == .mailbox(.allUnread)
                ) {
                    rootState.selectMailSidebar(.mailbox(.allUnread))
                }
                iPadSidebarRow(
                    title: "Saved",
                    systemImage: "star",
                    isSelected: rootState.mailSidebarSelection == .mailbox(.saved)
                ) {
                    rootState.selectMailSidebar(.mailbox(.saved))
                }
                iPadSidebarRow(
                    title: "Sent",
                    systemImage: "paperplane",
                    isSelected: rootState.mailSidebarSelection == .mailbox(.sent)
                ) {
                    rootState.selectMailSidebar(.mailbox(.sent))
                }

            } header: {
                Text("Mailboxes")
            }

            Section {
                ForEach(authManager.accounts) { account in
                    let count = unreadCount(forAccount: account.email)
                    iPadSidebarRow(
                        title: account.email,
                        systemImage: "person.crop.circle",
                        badge: count > 0 ? count : nil,
                        isSelected: rootState.mailSidebarSelection == .mailbox(.account(email: account.email))
                    ) {
                        rootState.selectMailSidebar(.mailbox(.account(email: account.email)))
                    }
                }
            } header: {
                HStack {
                    Text("Accounts")
                    Spacer()
                    Button {
                        Task { await addGmailAccount() }
                    } label: {
                        Image(systemName: "person.crop.circle.badge.plus")
                            .foregroundStyle(AppTheme.accent)
                    }
                    .buttonStyle(.plain)
                    .help("Add Google account")
                }
            }

            Section {
                TimelineView(.periodic(from: .now, by: 30)) { timeline in
                    VStack(spacing: 6) {
                        iPadStatusRow(
                            title: "Mail",
                            systemImage: "envelope",
                            lastRefreshed: snapshot?.timestamp,
                            isRefreshing: isRefreshing,
                            now: timeline.date
                        ) {
                            Task { await refreshMailbox() }
                        }
                        ForEach(featureStatusTools, id: \.0) { tool, feature in
                            iPadStatusRow(
                                title: tool.title,
                                systemImage: tool.systemImage,
                                lastRefreshed: refreshCenter.lastRefreshed[feature],
                                isRefreshing: refreshCenter.inFlight.contains(feature),
                                now: timeline.date
                            ) {
                                refreshCenter.request(feature)
                                if rootState.mailSidebarSelection != .tool(tool) {
                                    rootState.selectMailSidebar(.tool(tool))
                                }
                            }
                        }
                    }
                }
                .listRowBackground(Color.clear)
            } header: {
                Text("Last Refreshed")
            }
        }
        .listStyle(.sidebar)
        .scrollContentBackground(.hidden)
        .background(AppTheme.primaryBackground)
        .navigationTitle("Mail")
    }

    // MARK: - Detail

    @ViewBuilder
    private var mailDetailContent: some View {
        switch rootState.mailSidebarSelection {
        case .tool(let tool):
            toolDetail(tool)
        case .mailbox:
            mailboxDetail
        }
    }

    @ViewBuilder
    private var mailboxDetail: some View {
        if let session = inboxCatchUpAccount,
           case .mailbox(.account(let email)) = rootState.mailSidebarSelection,
           email.caseInsensitiveCompare(session.accountEmail) == .orderedSame {
            CatchUpView(
                accountId: session.accountId,
                accountEmail: session.accountEmail,
                onExit: { inboxCatchUpAccount = nil }
            )
            .environmentObject(authManager)
        } else if let thread = rootState.selectedThread, thread.key.hasValidThreadId {
            EmailThreadDetailScreen(summary: thread)
                .id(thread.id)
        } else if let emailId = rootState.selectedThreadId {
            EmailDetailView(emailId: emailId)
                .id(emailId)
        } else {
            ContentUnavailableView {
                Label("No Message Selected", systemImage: "envelope.open")
            } description: {
                Text("Select a message in the list.")
            }
            .foregroundStyle(AppTheme.secondaryText)
        }
    }

    /// Stories and Brief disappear when their Core Plugin (or AI as a whole) is switched off.
    private var featureStatusTools: [(AdaptiveRootState.MailTool, RefreshableFeature)] {
        [(.catchUp, .catchUp), (.stories, .stories), (.brief, .brief)].filter { isToolVisible($0.0) }
    }

    private func isToolVisible(_ tool: AdaptiveRootState.MailTool) -> Bool {
        switch tool {
        case .stories: return featureFlags.showsStories
        case .brief: return featureFlags.showsBrief
        default: return true
        }
    }

    @ViewBuilder
    private func toolDetail(_ tool: AdaptiveRootState.MailTool) -> some View {
        switch tool {
        case .dashboard:
            if let session = dashboardCatchUpAccount {
                CatchUpView(
                    accountId: session.accountId,
                    accountEmail: session.accountEmail,
                    onExit: { dashboardCatchUpAccount = nil }
                )
                .environmentObject(authManager)
            } else {
                DashboardView(
                    isMenuPresented: $rootState.showMenu,
                    onAccountCatchUp: { account in
                        dashboardCatchUpAccount = InboxCatchUpSession(
                            accountId: account.id,
                            accountEmail: account.email
                        )
                    }
                )
                .environmentObject(authManager)
            }
        case .catchUp:
            CatchUpView(
                onExit: {
                    rootState.selectMailSidebar(.tool(.dashboard))
                }
            )
            .environmentObject(authManager)
        case .stories:
            if let snap = snapshot {
                NewsletterInsightDeckView(
                    emails: snap.allEmails,
                    onDiveDeeper: { emailId in
                        rootState.mailNavigationPath.append(emailId)
                    },
                    onOpenLLMSettings: { showLLMSettings = true },
                    showsToolbarRefresh: false
                )
                .id(snap.timestamp)
            } else {
                iPadMailPlaceholder(
                    title: "Feed",
                    systemImage: "rectangle.stack.fill",
                    message: "Refresh your mailbox to load newsletter data."
                )
            }
        case .brief:
            if let snap = snapshot {
                DailyBriefingTabView(
                    allEmails: snap.allEmails,
                    onItemTap: { item in
                        rootState.mailNavigationPath.append(item.emailId)
                    },
                    onOpenLLMSettings: { showLLMSettings = true },
                    showsToolbarRefresh: false
                )
                .id(snap.timestamp)
            } else {
                iPadMailPlaceholder(
                    title: "Daily Briefing",
                    systemImage: "sparkles",
                    message: "Refresh your mailbox to load briefing data."
                )
            }
        case .analysis:
            MailboxInsightsView()
        case .unsubscribe:
            UnsubscribeManagerView()
        }
    }

    // MARK: - Data

    private func loadSnapshot() async {
        snapshot = await DashboardDataManager.shared.loadCachedSnapshot()
        if DashboardRefreshPolicy.shouldAutoSync(snapshot: snapshot, now: Date()), !isRefreshing {
            await refreshMailbox()
        }
    }

    private func refreshMailboxIfStale() async {
        let cached: DashboardDataSnapshot?
        if let snapshot {
            cached = snapshot
        } else {
            cached = await DashboardDataManager.shared.loadCachedSnapshot()
        }
        guard DashboardRefreshPolicy.shouldAutoSync(snapshot: cached, now: Date()) else { return }
        await refreshMailbox()
    }


    private func refreshMailbox() async {
        isRefreshing = true
        defer { isRefreshing = false }
        _ = await DashboardDataManager.shared.refreshData(shouldSync: true, progressCallback: nil)
        await loadSnapshot()
    }

    private func addGmailAccount() async {
        do {
            try await authManager.signInWithGoogle()
        } catch {
            logError("Add account failed: \(error)", category: "Auth")
        }
    }
}

private struct InboxCatchUpSession: Equatable {
    let accountId: Int?
    let accountEmail: String
}

// MARK: - Mailbox list column

private struct iPadMailboxListColumn: View {
    @EnvironmentObject private var appearanceSettings: AppearanceSettingsStore
    let scope: MailboxScope
    let snapshot: DashboardDataSnapshot?
    @Binding var selectedThreadId: Int?
    @Binding var selectedThread: EmailThreadSummary?
    var onCatchUp: ((Int?, String) -> Void)?

    @State private var readFilter: MailboxReadFilter = .all

    private var displayConfig: MailboxDisplayConfig {
        MailboxDisplayConfig.forScope(scope, readFilter: readFilter)
    }

    private var threadRows: [EmailThreadSummary] {
        guard let snapshot else { return [] }
        return MailboxThreadQuery.threads(in: snapshot, scope: scope, readFilter: readFilter)
    }

    private var showsAccountOnRows: Bool {
        switch scope {
        case .all, .allUnread, .saved, .sent:
            return true
        case .account, .accountSaved, .accountSent:
            return false
        }
    }

    private var scopedAccountEmail: String? {
        if case .account(let email) = scope {
            return email
        }
        return nil
    }

    private var catchUpEligibleCount: Int {
        guard let snapshot, let accountEmail = scopedAccountEmail else { return 0 }
        let local = CatchUpLoadSupport.localUnreadCount(for: accountEmail, in: snapshot.emails)
        let account = snapshot.accounts.first {
            $0.email.caseInsensitiveCompare(accountEmail) == .orderedSame
        }
        return CatchUpLoadSupport.displayUnreadCount(
            localNonStarred: local,
            gmailInboxUnread: account?.gmail_unread_count
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            if displayConfig.showsReadFilterChips {
                MailboxReadFilterBar(selection: $readFilter)
                Divider().opacity(0.3)
            }

            if threadRows.isEmpty {
                MailboxEmptyStateView(config: displayConfig)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(selection: $selectedThreadId) {
                    if displayConfig.showsUnreadCountHeader {
                        let unreadCount = threadRows.reduce(0) { $0 + $1.unreadCount }
                        if unreadCount > 0 {
                            Section {
                                MailboxUnreadCountHeader(count: unreadCount)
                            }
                        }
                    }

                    ForEach(threadRows) { thread in
                        MailboxThreadEmailRow(thread: thread, showsAccountEmail: showsAccountOnRows)
                            .tag(Optional(thread.id))
                            .listRowBackground(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(
                                        selectedThreadId == thread.id
                                            ? appearanceSettings.resolvedPalette.selectionHighlight
                                            : Color.clear
                                    )
                            )
                    }
                }
                .tint(appearanceSettings.resolvedPalette.accent)
                .scrollContentBackground(.hidden)
            }
        }
        .navigationTitle(displayConfig.navigationTitle)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let accountEmail = scopedAccountEmail, let onCatchUp {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        let accountId = snapshot?.accounts.first {
                            $0.email.caseInsensitiveCompare(accountEmail) == .orderedSame
                        }?.id
                        onCatchUp(accountId, accountEmail)
                    } label: {
                        if catchUpEligibleCount > 0 {
                            Label("Catch Up (\(catchUpEligibleCount))", systemImage: "bolt.fill")
                        } else {
                            Label("Catch Up", systemImage: "bolt.fill")
                        }
                    }
                }
            }
        }
        .onChange(of: scope) { _, _ in
            readFilter = .all
            selectedThreadId = nil
            selectedThread = nil
        }
        .onChange(of: selectedThreadId) { _, newId in
            guard let newId else {
                selectedThread = nil
                return
            }
            selectedThread = threadRows.first { $0.id == newId }
        }
        .onChange(of: readFilter) { _, _ in
            selectedThreadId = nil
            selectedThread = nil
        }
    }
}

// MARK: - Sidebar status row

private struct iPadStatusRow: View {
    let title: String
    let systemImage: String
    let lastRefreshed: Date?
    let isRefreshing: Bool
    let now: Date
    let onRefresh: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: systemImage)
                .font(.caption)
                .foregroundStyle(AppTheme.secondaryText)
                .frame(width: 18)
            Text(title)
                .font(AppTheme.subheadline)
                .foregroundStyle(AppTheme.primaryText)
            Spacer(minLength: 4)
            Text(isRefreshing ? "Refreshing…" : FeatureRefreshCenter.shortRelative(lastRefreshed, now: now))
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(isRefreshing ? AppTheme.accent : AppTheme.secondaryText)
            if isRefreshing {
                ProgressView()
                    .controlSize(.small)
                    .frame(width: 28, height: 28)
                    .accessibilityLabel("\(title) is refreshing")
            } else {
                Button(action: onRefresh) {
                    Image(systemName: "arrow.clockwise")
                        .font(.caption.weight(.medium))
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(AppTheme.secondaryText)
                .accessibilityLabel("Refresh \(title)")
            }
        }
    }
}

// MARK: - Sidebar row

private struct iPadSidebarRow: View {
    @EnvironmentObject private var appearanceSettings: AppearanceSettingsStore
    let title: String
    let systemImage: String
    var badge: Int? = nil
    var accessibilityIdentifier: String? = nil
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack {
                Label(title, systemImage: systemImage)
                    .font(AppTheme.body)
                    .foregroundStyle(isSelected ? AppTheme.primaryText : AppTheme.secondaryText)
                Spacer()
                if let badge, badge > 0 {
                    Text("\(badge)")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(AppTheme.primaryBackground)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(appearanceSettings.resolvedPalette.accent))
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .modifier(OptionalAccessibilityIdentifierModifier(identifier: accessibilityIdentifier))
        .listRowBackground(
            isSelected
                ? appearanceSettings.resolvedPalette.selectionHighlight
                : Color.clear
        )
    }
}

private struct OptionalAccessibilityIdentifierModifier: ViewModifier {
    let identifier: String?

    func body(content: Content) -> some View {
        if let identifier {
            content.accessibilityIdentifier(identifier)
        } else {
            content
        }
    }
}

private struct iPadMailPlaceholder: View {
    let title: String
    let systemImage: String
    let message: String

    var body: some View {
        ContentUnavailableView {
            Label(title, systemImage: systemImage)
        } description: {
            Text(message)
        }
        .foregroundStyle(AppTheme.secondaryText)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(AppTheme.primaryBackground)
    }
}
