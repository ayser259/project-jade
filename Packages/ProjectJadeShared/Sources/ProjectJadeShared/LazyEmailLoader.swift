//
//  LazyEmailLoader.swift
//  ProjectJade
//
//  Progressive email loader for Catch Up view.
//  Keeps a sliding runway of full conversations ahead of the card being reviewed.
//

import Foundation
import Combine
import SwiftUI

// Notification for when email metadata is loaded
public extension Notification.Name {
    static let emailMetadataLoaded = Notification.Name("emailMetadataLoaded")
    static let starredEmailsUpdated = Notification.Name("starredEmailsUpdated")
    /// Posted when an email's read status changes (marked as read or unread)
    static let emailReadStatusChanged = Notification.Name("emailReadStatusChanged")
    /// Posted when an email's starred status changes
    static let emailStarredStatusChanged = Notification.Name("emailStarredStatusChanged")
    /// Generic notification when any email status changes - dashboard should reload
    static let dashboardNeedsUpdate = Notification.Name("dashboardNeedsUpdate")
}

/// State of a single email in the loading queue
public enum EmailLoadState: Equatable {
    case pending       // Not yet loaded
    case loading       // Currently being fetched
    case loaded        // Content available
    case failed        // Failed to load
}

/// Manages progressive loading of email content for Catch Up
@MainActor
public class LazyEmailLoader: ObservableObject {
    // MARK: - Published State
    
    /// Metadata for all emails (loaded upfront - lightweight)
    @Published public private(set) var emailMetadata: [EmailMetadata] = []
    
    /// Catch Up deck: one item per unread thread.
    @Published public private(set) var catchUpThreads: [CatchUpThreadItem] = []
    
    /// Loaded full-thread conversations keyed by thread stable id.
    @Published public private(set) var loadedConversations: [Int: EmailThreadConversation] = [:]
    
    /// Loading state per thread (stable list id).
    @Published public private(set) var threadLoadStates: [Int: EmailLoadState] = [:]
    
    /// Full email details (legacy per-message cache, still used during migration)
    @Published public private(set) var loadedEmails: [Int: EmailDetail] = [:]
    
    /// Loading state per email (legacy)
    @Published public private(set) var loadStates: [Int: EmailLoadState] = [:]
    
    /// Current index in the thread deck
    @Published public var currentIndex: Int = 0
    
    /// Whether initial metadata is loading
    @Published public private(set) var isLoadingMetadata: Bool = false
    
    /// Whether live Gmail listing/metadata fetch is still running after the deck is shown.
    @Published public private(set) var isFetchingLiveUpdates: Bool = false
    
    /// Whether we're ready to show cards (seeded snapshot or first thread loaded)
    @Published public private(set) var isReadyToShow: Bool = false
    
    /// Count of emails removed during this session
    @Published public private(set) var removedCount: Int = 0

    /// IDs of emails the user has already processed (kept unread or removed) this session.
    /// Used as a safety net to prevent a background metadata sort from re-surfacing them.
    @Published public private(set) var sessionSeenEmailIds: Set<Int> = []
    @Published public private(set) var sessionSeenThreadIds: Set<Int> = []
    
    /// Desired account order for grouped sorting (account emails in priority order).
    /// Set this before calling `loadMetadata()` or any time before the background sort completes.
    public var accountOrder: [String] = []

    // MARK: - Private State
    
    private let gmailService = GmailAPIService.shared
    private var accountId: Int?
    private var accountEmail: String?
    private var prefetchTask: Task<Void, Never>?
    private var prefetchToken = 0
    private var inflightLoads: [Int: Task<Void, Never>] = [:]
    private var loadGeneration = 0
    
    // MARK: - Computed Properties
    
    /// Total number of threads in the deck
    public var totalEmailCount: Int {
        catchUpThreads.count
    }
    
    /// Number of threads left to review
    public var remainingCount: Int {
        max(0, catchUpThreads.count - currentIndex)
    }
    
    public var currentThread: CatchUpThreadItem? {
        guard currentIndex < catchUpThreads.count else { return nil }
        return catchUpThreads[currentIndex]
    }
    
    /// Current thread conversation (if loaded)
    public var currentConversation: EmailThreadConversation? {
        guard let thread = currentThread else { return nil }
        return loadedConversations[thread.id]
    }
    
    /// Selected action-target message in the current thread.
    public var currentEmail: EmailDetail? {
        currentConversation?.selectedMessage
    }
    
    /// Whether current thread conversation is loaded
    public var isCurrentLoaded: Bool {
        guard let thread = currentThread else { return false }
        return loadedConversations[thread.id] != nil
    }

    public var currentLoadState: EmailLoadState {
        guard let thread = currentThread else { return .failed }
        return threadLoadStates[thread.id] ?? .pending
    }
    
    /// Whether there are more threads to show
    public var hasMoreEmails: Bool {
        currentIndex < catchUpThreads.count
    }
    
    /// Get email at a specific index (if loaded)
    public func emailAt(index: Int) -> EmailDetail? {
        guard index < emailMetadata.count else { return nil }
        let metadata = emailMetadata[index]
        return loadedEmails[metadata.id]
    }
    
    /// Check if email at index is loaded
    public func isLoadedAt(index: Int) -> Bool {
        guard index < emailMetadata.count else { return false }
        let metadata = emailMetadata[index]
        return loadedEmails[metadata.id] != nil
    }
    
    // MARK: - Initialization
    
    public init(accountId: Int? = nil, accountEmail: String? = nil) {
        self.accountId = accountId
        self.accountEmail = accountEmail
    }
    
    deinit {
        prefetchTask?.cancel()
        for task in inflightLoads.values {
            task.cancel()
        }
    }
    
    // MARK: - Public Methods
    
    /// Load metadata for all unread emails, seeding from dashboard snapshot first.
    public func loadMetadata() async {
        isLoadingMetadata = true
        isFetchingLiveUpdates = false
        
        logInfo("LazyEmailLoader: Starting Catch Up load (snapshot seed + paginated unread listing)", category: "Email")
        
        let accounts = gmailService.getAllAccounts()
        let targetAccounts: [GmailAccount]
        
        if let email = accountEmail {
            targetAccounts = accounts.filter {
                $0.email.caseInsensitiveCompare(email) == .orderedSame
            }
        } else {
            targetAccounts = accounts
        }
        
        guard !targetAccounts.isEmpty else {
            isLoadingMetadata = false
            isReadyToShow = true
            return
        }

        let allowedEmails = Set(targetAccounts.map(\.email))
        let snapshot = await DashboardDataManager.shared.loadCachedSnapshot()
        let seededMetadata = snapshot.map {
            CatchUpLoadSupport.seedMetadata(
                from: $0,
                accountEmail: accountEmail,
                allowedAccountEmails: allowedEmails
            )
        } ?? []

        if !seededMetadata.isEmpty {
            var seeded = seededMetadata
            sortEmails(&seeded)
            emailMetadata = seeded
            for meta in seededMetadata where loadStates[meta.id] == nil {
                loadStates[meta.id] = .pending
            }
            rebuildCatchUpThreads()
            isReadyToShow = true
            logInfo(
                "LazyEmailLoader: Seeded \(seededMetadata.count) unread emails from dashboard snapshot (\(catchUpThreads.count) threads)",
                category: "Email"
            )
            if !catchUpThreads.isEmpty {
                scheduleConversationPrefetch()
            }
        }

        let deferDelay = CatchUpLoadSupport.liveFetchDeferDelayNanoseconds(snapshotTimestamp: snapshot?.timestamp)
        if deferDelay > 0 {
            logInfo("LazyEmailLoader: Deferring live Gmail fetch briefly while dashboard sync finishes", category: "Email")
            try? await Task.sleep(nanoseconds: deferDelay)
        }

        isFetchingLiveUpdates = true

        // PHASE 1: Paginated unread ID listing via label IDs (not search).
        var allMessageRefs: [(account: GmailAccount, id: String, threadId: String)] = []
        
        for account in targetAccounts {
            do {
                logInfo("LazyEmailLoader: Listing unread inbox IDs for \(account.email)", category: "Email")
                let messageRefs = try await gmailService.listAllUnreadInboxMessageRefs(for: account)
                
                for ref in messageRefs {
                    allMessageRefs.append((account: account, id: ref.id, threadId: ref.threadId))
                }
                logInfo("LazyEmailLoader: Got \(messageRefs.count) unread IDs for \(account.email)", category: "Email")
            } catch {
                logError("LazyEmailLoader: Error listing unread IDs for \(account.email): \(error)", category: "Email")
            }
        }

        let refsNeedingMetadata = CatchUpLoadSupport.messageRefsNeedingMetadata(
            refs: allMessageRefs,
            existingMetadata: emailMetadata
        )

        guard !allMessageRefs.isEmpty || !emailMetadata.isEmpty else {
            logInfo("LazyEmailLoader: No unread emails found", category: "Email")
            isLoadingMetadata = false
            isFetchingLiveUpdates = false
            isReadyToShow = true
            return
        }

        // PHASE 2: Priority-load the first thread if we don't have content yet.
        if !isReadyToShow, let firstRef = allMessageRefs.first {
            logInfo("LazyEmailLoader: Priority loading first unread email", category: "Email")
            await priorityLoadFirstEmail(firstRef)
        }

        // PHASE 3: Fetch metadata only for IDs missing from the snapshot seed.
        if !refsNeedingMetadata.isEmpty {
            await loadRemainingMetadata(messageRefs: refsNeedingMetadata, rebuildIncrementally: true)
        } else {
            await finalizeMetadataSortAndNotify()
        }

        isLoadingMetadata = false
        isFetchingLiveUpdates = false

        if !isReadyToShow {
            isReadyToShow = true
        }

        scheduleConversationPrefetch()
        
        logInfo(
            "LazyEmailLoader: Full initialization complete. \(emailMetadata.count) emails, \(catchUpThreads.count) threads",
            category: "Email"
        )
    }

    private func priorityLoadFirstEmail(_ firstRef: (account: GmailAccount, id: String, threadId: String)) async {
        do {
            let details = try await gmailService.batchGetFullEmailDetails(
                for: firstRef.account,
                gmailIds: [firstRef.id]
            )

            guard let firstEmail = details.first, !firstEmail.is_starred else {
                logInfo("LazyEmailLoader: Skipping starred or missing first email", category: "Email")
                return
            }

            let tempMetadata = EmailMetadata(
                id: firstEmail.id,
                gmail_id: firstEmail.gmail_id,
                thread_id: firstEmail.thread_id,
                subject: firstEmail.subject,
                sender: firstEmail.sender,
                sender_name: firstEmail.sender_name,
                snippet: firstEmail.snippet,
                is_read: firstEmail.is_read,
                is_starred: firstEmail.is_starred,
                labels: firstEmail.labels,
                received_at: firstEmail.received_at,
                account_email: firstEmail.account_email
            )

            emailMetadata = CatchUpLoadSupport.mergeUniqueMetadata(existing: emailMetadata, adding: [tempMetadata])
            loadedEmails[firstEmail.id] = firstEmail
            loadStates[firstEmail.id] = .loaded
            rebuildCatchUpThreads()

            if !catchUpThreads.isEmpty {
                scheduleConversationPrefetch()
            }
            isReadyToShow = true
            logSuccess("LazyEmailLoader: First email loaded and ready!", category: "Email")
        } catch {
            logError("LazyEmailLoader: Error loading first email: \(error)", category: "Email")
        }
    }
    
    /// Load metadata for emails not already seeded from the dashboard snapshot.
    private func loadRemainingMetadata(
        messageRefs: [(account: GmailAccount, id: String, threadId: String)],
        rebuildIncrementally: Bool = false
    ) async {
        let groupedByAccount = Dictionary(grouping: messageRefs) { $0.account.email }
        
        for (_, refs) in groupedByAccount {
            guard let account = refs.first?.account else { continue }
            let messageIds = refs.map { $0.id }
            let batchSize = CatchUpLoadSupport.metadataBatchSize
            let batches = stride(from: 0, to: messageIds.count, by: batchSize).map { start in
                let end = min(start + batchSize, messageIds.count)
                return Array(messageIds[start..<end])
            }
            
            for batch in batches {
                await yieldMetadataWhileRunwayCatchesUp()
                if batch != batches.first {
                    try? await Task.sleep(nanoseconds: 100_000_000)
                }

                do {
                    let messages = try await fetchMetadataBatchWithRetry(for: account, messageIds: batch)
                    var batchMetadata: [EmailMetadata] = []

                    for gmailMessage in messages {
                        guard gmailMessage.labelIds.contains("UNREAD"),
                              gmailMessage.labelIds.contains("INBOX"),
                              !gmailMessage.labelIds.contains("STARRED") else {
                            continue
                        }

                        let emailId = gmailService.getEmailId(for: gmailMessage.id)
                        let metadata = gmailService.parseEmailMetadata(
                            from: gmailMessage,
                            accountEmail: account.email,
                            emailId: emailId
                        )
                        batchMetadata.append(metadata)
                    }

                    emailMetadata = CatchUpLoadSupport.mergeUniqueMetadata(
                        existing: emailMetadata,
                        adding: batchMetadata
                    )
                    for metadata in batchMetadata where loadStates[metadata.id] == nil {
                        loadStates[metadata.id] = .pending
                    }

                    if rebuildIncrementally {
                        sortMetadataPreservingProcessedPrefix()
                        rebuildCatchUpThreads()
                        scheduleConversationPrefetch()
                    }
                } catch {
                    logError("LazyEmailLoader: Error loading metadata batch after retries: \(error)", category: "Email")
                }
            }
        }

        await finalizeMetadataSortAndNotify()
    }

    private func fetchMetadataBatchWithRetry(
        for account: GmailAccount,
        messageIds: [String]
    ) async throws -> [GmailMessage] {
        var lastError: Error?
        let maxRetries = CatchUpLoadSupport.metadataBatchMaxRetries

        for attempt in 0..<maxRetries {
            if attempt > 0 {
                let delay = CatchUpLoadSupport.metadataBatchRetryDelayNanoseconds(attempt: attempt)
                if delay > 0 {
                    try await Task.sleep(nanoseconds: delay)
                }
            }

            do {
                return try await gmailService.batchGetMessagesMetadata(for: account, messageIds: messageIds)
            } catch {
                lastError = error
                // Auth failures and cancellation won't fix themselves on a retry.
                if GmailRetryPolicy.classify(error) == .fatal { throw error }
                logError(
                    "LazyEmailLoader: Metadata batch failed (attempt \(attempt + 1)/\(maxRetries)): \(error)",
                    category: "Email"
                )
            }
        }

        throw lastError ?? GmailAPIError.apiError("Failed to load metadata batch")
    }

    private func sortMetadataPreservingProcessedPrefix() {
        if currentIndex > 0 && currentIndex <= emailMetadata.count {
            let seen = Array(emailMetadata[0..<currentIndex])
            var unseen = Array(emailMetadata[currentIndex...])
            sortEmails(&unseen)
            emailMetadata = seen + unseen
        } else {
            sortEmails(&emailMetadata)
        }
    }

    private func finalizeMetadataSortAndNotify() async {
        sortMetadataPreservingProcessedPrefix()
        await saveToCacheAndNotify(emailMetadata)
        rebuildCatchUpThreads()
        logInfo(
            "LazyEmailLoader: Metadata load complete. \(emailMetadata.count) emails, \(catchUpThreads.count) threads",
            category: "Email"
        )
    }
    
    private func rebuildCatchUpThreads() {
        var threads = EmailThreadGrouping.catchUpThreads(from: emailMetadata, accountOrder: accountOrder)
        if !sessionSeenThreadIds.isEmpty {
            threads = threads.filter { !sessionSeenThreadIds.contains($0.id) }
        }
        catchUpThreads = threads
        if currentIndex >= catchUpThreads.count {
            currentIndex = max(0, catchUpThreads.count - 1)
        }
        advancePastSeenThreads()
    }
    
    /// Sort emails: by accountOrder position first, then by received_at descending within each account.
    /// If accountOrder is empty, sort purely by received_at descending.
    private func sortEmails(_ emails: inout [EmailMetadata]) {
        if accountOrder.isEmpty {
            emails.sort { $0.received_at > $1.received_at }
        } else {
            emails.sort { a, b in
                let ai = accountOrder.firstIndex(of: a.account_email) ?? accountOrder.count
                let bi = accountOrder.firstIndex(of: b.account_email) ?? accountOrder.count
                if ai != bi { return ai < bi }
                return a.received_at > b.received_at
            }
        }
    }

    /// Save metadata to cache and notify dashboard to update
    private func saveToCacheAndNotify(_ metadata: [EmailMetadata]) async {
        // Save metadata directly to cache
        await EmailCache.shared.saveEmailMetadata(metadata, accountId: accountId)
        
        // Convert to EmailListItem for dashboard snapshot
        let emailItems = metadata.map { $0.toEmailListItem() }
        await DashboardDataManager.shared.replaceUnreadEmails(emailItems, forAccountEmail: accountEmail)
        
        // Post notification so Dashboard can refresh its UI
        await MainActor.run {
            NotificationCenter.default.post(name: .emailMetadataLoaded, object: nil, userInfo: ["count": metadata.count])
        }
    }
    
    /// Remove current thread from the deck (after all unread handled or explicit skip).
    public func removeCurrentEmail() {
        removeCurrentThread()
    }
    
    public func removeCurrentThread() {
        guard let thread = currentThread else { return }
        sessionSeenThreadIds.insert(thread.id)
        for meta in thread.unreadMetadata {
            sessionSeenEmailIds.insert(meta.id)
            emailMetadata.removeAll { $0.id == meta.id }
        }
        catchUpThreads.remove(at: currentIndex)
        loadedConversations.removeValue(forKey: thread.id)
        threadLoadStates.removeValue(forKey: thread.id)
        removedCount += 1

        if !catchUpThreads.isEmpty, currentIndex >= catchUpThreads.count {
            currentIndex = max(0, catchUpThreads.count - 1)
        }
        advancePastSeenThreads()
        scheduleConversationPrefetch()
    }
    
    /// Mark one message read inside the current thread; remove thread if no unread remain.
    public func markMessageReadInCurrentThread(emailId: Int) {
        markMessagesReadInCurrentThread(emailIds: [emailId])
    }

    /// Mark multiple messages read inside the current thread; remove thread if no unread remain.
    public func markMessagesReadInCurrentThread(emailIds: [Int]) {
        guard var conversation = currentConversation else {
            removeCurrentThread()
            return
        }
        let ids = Set(emailIds)
        for detail in conversation.messages where ids.contains(detail.id) {
            let updated = detail.updating(isRead: true)
            conversation.updateMessage(updated)
            loadedEmails[detail.id] = updated
        }
        emailMetadata.removeAll { ids.contains($0.id) }
        let threadId = conversation.key.stableListId
        loadedConversations[threadId] = conversation
        if !conversation.hasUnread {
            removeCurrentThread()
        } else {
            conversation.selectMessage(id: EmailThreadConversation.defaultActionTargetId(in: conversation.messages))
            loadedConversations[threadId] = conversation
            rebuildCatchUpThreads()
            scheduleConversationPrefetch()
        }
    }

    /// Move to the previous email in the deck (desktop feed navigation).
    public func moveToPrevious() {
        guard currentIndex > 0 else { return }
        currentIndex -= 1
        scheduleConversationPrefetch()
    }

    /// Focus a specific row (desktop feed tap); keeps prefetch aligned with the focused card.
    public func selectIndex(_ index: Int) {
        guard index >= 0, index < catchUpThreads.count else { return }
        currentIndex = index
        scheduleConversationPrefetch()
    }
    
    /// Move to next thread (for "Review Later" / keep unread — thread stays in Gmail unread).
    public func moveToNext() {
        if let thread = currentThread {
            sessionSeenThreadIds.insert(thread.id)
        }
        currentIndex += 1
        advancePastSeenThreads()
        scheduleConversationPrefetch()
    }

    private func advancePastSeenThreads() {
        while currentIndex < catchUpThreads.count,
              sessionSeenThreadIds.contains(catchUpThreads[currentIndex].id) {
            currentIndex += 1
        }
    }
    
    private func advancePastSeen() {
        advancePastSeenThreads()
    }
    
    /// Reset the loader for a fresh start
    public func reset() {
        loadGeneration += 1
        prefetchToken += 1
        prefetchTask?.cancel()
        prefetchTask = nil
        for task in inflightLoads.values {
            task.cancel()
        }
        inflightLoads = [:]
        emailMetadata = []
        catchUpThreads = []
        loadedConversations = [:]
        threadLoadStates = [:]
        loadedEmails = [:]
        loadStates = [:]
        currentIndex = 0
        isReadyToShow = false
        isFetchingLiveUpdates = false
        removedCount = 0
        sessionSeenEmailIds = []
        sessionSeenThreadIds = []
    }
    
    // MARK: - Conversation runway

    /// Fill conversations ahead of the current card. In-flight fetches keep running when the card changes.
    public func ensureUpcomingThreadsLoaded() {
        scheduleConversationPrefetch()
    }

    private func scheduleConversationPrefetch() {
        guard prefetchTask == nil else { return }
        guard hasSchedulableRunwayThreads() else { return }
        prefetchToken += 1
        let token = prefetchToken
        prefetchTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.runConversationPrefetch()
            self.finishPrefetchLoop(token: token)
        }
    }

    private func finishPrefetchLoop(token: Int) {
        guard token == prefetchToken else { return }
        prefetchTask = nil
        guard hasSchedulableRunwayThreads() else { return }
        scheduleConversationPrefetch()
    }

    private func hasSchedulableRunwayThreads() -> Bool {
        !runwayIdsNeedingLoad().isEmpty
    }

    private func runwayIdsNeedingLoad() -> [Int] {
        CatchUpLoadSupport.conversationIdsNeedingLoad(
            threadIds: catchUpThreads.map(\.id),
            currentIndex: currentIndex,
            loadStates: threadLoadStates,
            inflightIds: Set(inflightLoads.keys)
        )
    }

    private func unloadedRunwayCount() -> Int {
        CatchUpLoadSupport.unloadedRunwayCount(
            threadIds: catchUpThreads.map(\.id),
            currentIndex: currentIndex,
            loadStates: threadLoadStates
        )
    }

    /// Pause metadata backfill while the cards the user is about to open are still fetching.
    private func yieldMetadataWhileRunwayCatchesUp() async {
        scheduleConversationPrefetch()
        let deadline = Date().addingTimeInterval(
            TimeInterval(CatchUpLoadSupport.metadataYieldTimeoutNanoseconds) / 1_000_000_000
        )
        while Date() < deadline {
            if unloadedRunwayCount() == 0 { return }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
    }

    private func runConversationPrefetch() async {
        while !Task.isCancelled {
            let ids = Array(
                runwayIdsNeedingLoad().prefix(CatchUpLoadSupport.conversationPrefetchConcurrency)
            )
            if ids.isEmpty { return }
            await withTaskGroup(of: Void.self) { group in
                for id in ids {
                    group.addTask { @MainActor in
                        await self.loadConversation(forThreadId: id)
                    }
                }
            }
        }
    }

    /// Load the full conversation for a thread deck index. Joins a fetch already in flight for that thread.
    public func loadThread(at index: Int) async {
        guard index >= 0, index < catchUpThreads.count else { return }
        await loadConversation(forThreadId: catchUpThreads[index].id)
    }

    private func loadConversation(forThreadId id: Int) async {
        if threadLoadStates[id] == .loaded, loadedConversations[id] != nil {
            return
        }
        if let existing = inflightLoads[id] {
            await existing.value
            return
        }
        let state = threadLoadStates[id] ?? .pending
        guard state == .pending || state == .failed || state == .loading else { return }

        let generation = loadGeneration
        let task = Task<Void, Never> { @MainActor [weak self] in
            guard let self else { return }
            await self.fetchConversation(threadId: id, generation: generation)
        }
        inflightLoads[id] = task
        await task.value
        if inflightLoads[id] == task {
            inflightLoads[id] = nil
        }
    }

    private func fetchConversation(threadId id: Int, generation: Int) async {
        guard generation == loadGeneration else { return }
        guard let item = catchUpThreads.first(where: { $0.id == id }) else { return }
        threadLoadStates[id] = .loading
        do {
            let conversation = try await ThreadConversationService.shared.loadConversation(
                key: item.key,
                summary: item.summary
            )
            guard generation == loadGeneration else { return }
            guard catchUpThreads.contains(where: { $0.id == id }) else { return }
            loadedConversations[id] = conversation
            threadLoadStates[id] = .loaded
            for message in conversation.messages {
                loadedEmails[message.id] = message
                loadStates[message.id] = .loaded
            }
        } catch is CancellationError {
            guard generation == loadGeneration else { return }
            if threadLoadStates[id] == .loading {
                threadLoadStates[id] = .pending
            }
        } catch {
            guard generation == loadGeneration else { return }
            logError("LazyEmailLoader: failed to load thread \(item.key.threadId): \(error)", category: "Email")
            threadLoadStates[id] = .failed
        }
    }
    
    public func loadEmail(at index: Int) async {
        await loadThread(at: index)
    }
    
    public func updateCurrentConversation(_ conversation: EmailThreadConversation) {
        loadedConversations[conversation.key.stableListId] = conversation
        for message in conversation.messages {
            loadedEmails[message.id] = message
        }
    }
    
    public func bindingForConversation(threadStableId: Int) -> Binding<EmailThreadConversation>? {
        guard let conversation = loadedConversations[threadStableId] else { return nil }
        return Binding(
            get: { self.loadedConversations[threadStableId] ?? conversation },
            set: { newValue in
                self.loadedConversations[threadStableId] = newValue
                for message in newValue.messages {
                    self.loadedEmails[message.id] = message
                }
            }
        )
    }
    
    public func conversation(at index: Int) -> EmailThreadConversation? {
        guard index < catchUpThreads.count else { return nil }
        return loadedConversations[catchUpThreads[index].id]
    }

    public func retryCurrentEmail() async {
        guard let thread = currentThread else { return }
        threadLoadStates[thread.id] = .pending
        await loadThread(at: currentIndex)
    }

    public func skipCurrentFailedEmail() {
        guard currentLoadState == .failed else { return }
        moveToNext()
    }
}

