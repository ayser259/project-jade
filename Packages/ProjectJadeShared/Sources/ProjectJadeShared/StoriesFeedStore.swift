import Foundation

/// What syncs between devices for the Feed: which stories were read, and bookmark on/off with when.
/// Story ids are stable across devices (hash of the Gmail id and story index).
struct FeedSyncLog: Codable, Equatable, Sendable {
    struct Mark: Codable, Equatable, Sendable {
        var on: Bool
        var at: Date
    }

    var reviewed: [String: Date] = [:]
    var bookmarks: [String: Mark] = [:]

    /// Union of reads; newest bookmark decision wins.
    func merged(with other: FeedSyncLog) -> FeedSyncLog {
        var result = self
        for (id, date) in other.reviewed {
            result.reviewed[id] = max(result.reviewed[id] ?? .distantPast, date)
        }
        for (id, mark) in other.bookmarks {
            if let mine = result.bookmarks[id], mine.at >= mark.at { continue }
            result.bookmarks[id] = mark
        }
        return result
    }

    /// Reads older than the Feed keeps stories; bookmark removals after the same window.
    mutating func prune(before cutoff: Date) {
        reviewed = reviewed.filter { $0.value >= cutoff }
        bookmarks = bookmarks.filter { $0.value.on || $0.value.at >= cutoff }
    }
}

private struct StoriesFeedState: Codable {
    var schemaVersion: Int
    var stories: [InsightCard]
    /// Story cards marked read; bookmarked cards stay in `stories` and are listed here too.
    var reviewedStoryIds: [Int]
    var bookmarkedStoryIds: [Int]
    var lastGeneratedAt: Date?
    var promptStates: [Int: StoryPromptState]
    var syncLog = FeedSyncLog()

    enum CodingKeys: String, CodingKey {
        case schemaVersion, stories, reviewedStoryIds, bookmarkedStoryIds, lastGeneratedAt, promptStates, syncLog
    }

    init(
        schemaVersion: Int,
        stories: [InsightCard],
        reviewedStoryIds: [Int],
        bookmarkedStoryIds: [Int],
        lastGeneratedAt: Date?,
        promptStates: [Int: StoryPromptState]
    ) {
        self.schemaVersion = schemaVersion
        self.stories = stories
        self.reviewedStoryIds = reviewedStoryIds
        self.bookmarkedStoryIds = bookmarkedStoryIds
        self.lastGeneratedAt = lastGeneratedAt
        self.promptStates = promptStates
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try c.decode(Int.self, forKey: .schemaVersion)
        stories = try c.decode([InsightCard].self, forKey: .stories)
        reviewedStoryIds = try c.decodeIfPresent([Int].self, forKey: .reviewedStoryIds) ?? []
        bookmarkedStoryIds = try c.decodeIfPresent([Int].self, forKey: .bookmarkedStoryIds) ?? []
        lastGeneratedAt = try c.decodeIfPresent(Date.self, forKey: .lastGeneratedAt)
        promptStates = try c.decode([Int: StoryPromptState].self, forKey: .promptStates)
        syncLog = try c.decodeIfPresent(FeedSyncLog.self, forKey: .syncLog) ?? FeedSyncLog()
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(schemaVersion, forKey: .schemaVersion)
        try c.encode(stories, forKey: .stories)
        try c.encode(reviewedStoryIds, forKey: .reviewedStoryIds)
        try c.encode(bookmarkedStoryIds, forKey: .bookmarkedStoryIds)
        try c.encodeIfPresent(lastGeneratedAt, forKey: .lastGeneratedAt)
        try c.encode(promptStates, forKey: .promptStates)
        try c.encode(syncLog, forKey: .syncLog)
    }
}

private struct LegacyStoriesFeedState: Codable {
    var stories: [InsightCard]
    var promptedEmailIds: Set<Int>
}

/// Legacy schema 2 (no review/bookmark fields).
private struct StoriesFeedStateV2: Codable {
    var schemaVersion: Int
    var stories: [InsightCard]
    var promptStates: [Int: StoryPromptState]
}

public actor StoriesFeedStore {
    public static let shared = StoriesFeedStore()

    private static let schemaVersion = 3
    private static let maxStories = 200
    private static let successRetentionDays = 45
    private static let failureRetentionDays = 14

    private let fileName: String
    private let appSupportFolderName: String
    private var state = StoriesFeedState(
        schemaVersion: schemaVersion,
        stories: [],
        reviewedStoryIds: [],
        bookmarkedStoryIds: [],
        lastGeneratedAt: nil,
        promptStates: [:]
    )
    private var didLoad = false

    public init(
        fileName: String = "stories_feed_state.json",
        appSupportFolderName: String = "ProjectJade"
    ) {
        self.fileName = fileName
        self.appSupportFolderName = appSupportFolderName
    }

    /// Main feed: unreviewed stories (bookmark state does not hide from main until reviewed).
    public func stories() async -> [InsightCard] {
        await ensureLoaded()
        let reviewed = Set(state.reviewedStoryIds)
        return state.stories.filter { !reviewed.contains($0.id) }
    }

    /// All bookmarked cards (including reviewed+bookmarked).
    public func bookmarkedStories() async -> [InsightCard] {
        await ensureLoaded()
        let ids = Set(state.bookmarkedStoryIds)
        return state.stories.filter { ids.contains($0.id) }
    }

    public func isBookmarked(storyId: Int) async -> Bool {
        await ensureLoaded()
        return state.bookmarkedStoryIds.contains(storyId)
    }

    public func bookmarkedStoryIdSet() async -> Set<Int> {
        await ensureLoaded()
        return Set(state.bookmarkedStoryIds)
    }

    /// Every stored card, read ones included, in feed order.
    public func allStoredStories() async -> [InsightCard] {
        await ensureLoaded()
        return state.stories
    }

    /// Swaps one newsletter's cards for the copy in iCloud so every device shows the same text.
    /// Card IDs are deterministic, so read and bookmark state carries over. Returns whether anything changed.
    @discardableResult
    public func replaceStories(forEmailId emailId: Int, with cards: [InsightCard]) async -> Bool {
        await ensureLoaded()
        guard let updated = FeedConvergence.replacing(emailId: emailId, with: cards, in: state.stories) else {
            return false
        }
        state.stories = updated
        pruneState(now: Date())
        await persistCacheOnly()
        return true
    }

    public func lastGeneratedAt() async -> Date? {
        await ensureLoaded()
        return state.lastGeneratedAt
    }

    public func setLastGeneratedAt(_ date: Date?) async {
        await ensureLoaded()
        state.lastGeneratedAt = date
        pruneState(now: Date())
        await persistCacheOnly()
    }

    public func promptStates() async -> [Int: StoryPromptState] {
        await ensureLoaded()
        return state.promptStates
    }

    public func appendStories(_ newStories: [InsightCard]) async {
        await ensureLoaded()

        let existingStoryIDs = Set(state.stories.map { $0.id })
        var appendable = newStories.filter { !existingStoryIDs.contains($0.id) }
        // Read on another device: keep only if bookmarked there (then it shows as read + bookmarked).
        appendable = appendable.filter { story in
            let key = String(story.id)
            guard state.syncLog.reviewed[key] != nil else { return true }
            return state.syncLog.bookmarks[key]?.on == true
        }
        for story in appendable {
            let key = String(story.id)
            if state.syncLog.bookmarks[key]?.on == true, !state.bookmarkedStoryIds.contains(story.id) {
                state.bookmarkedStoryIds.append(story.id)
            }
            if state.syncLog.reviewed[key] != nil, !state.reviewedStoryIds.contains(story.id) {
                state.reviewedStoryIds.append(story.id)
            }
        }
        state.stories.append(contentsOf: appendable)
        pruneState(now: Date())
        await persistCacheOnly()
    }

    public func applyPromptOutcome(_ outcome: StoryPromptOutcome) async {
        await ensureLoaded()
        var promptState = state.promptStates[outcome.emailId] ?? StoryPromptState()
        let now = Date()
        promptState.attempts += 1
        promptState.lastAttemptAt = now

        switch outcome.result {
        case .success:
            promptState.status = .succeeded
            promptState.lastSuccessAt = now
            promptState.lastError = nil
            promptState.cooldownUntil = nil
        case .failed(let reason):
            promptState.status = .failed
            promptState.lastError = reason
            let exponent = max(promptState.attempts - 1, 0)
            let backoffMinutes = min(pow(2.0, Double(exponent)) * 15.0, 24.0 * 60.0)
            promptState.cooldownUntil = now.addingTimeInterval(backoffMinutes * 60.0)
        case .empty:
            // The model read the newsletter and found nothing worth a story; re-asking would only burn tokens.
            promptState.status = .succeeded
            promptState.lastSuccessAt = now
            promptState.lastError = "No matching insights."
            promptState.cooldownUntil = nil
        }

        state.promptStates[outcome.emailId] = promptState
        pruneState(now: now)
        await persistCacheOnly()
    }

    /// Mark story as read. Bookmarked stories stay in storage for the Bookmarked list; others are removed.
    public func markReviewed(storyId: Int) async {
        await ensureLoaded()
        state.syncLog.reviewed[String(storyId)] = Date()
        shareSyncLog()
        if state.bookmarkedStoryIds.contains(storyId) {
            if !state.reviewedStoryIds.contains(storyId) {
                state.reviewedStoryIds.append(storyId)
            }
        } else {
            state.stories.removeAll { $0.id == storyId }
        }
        pruneState(now: Date())
        await persistCacheOnly()
    }

    public func bookmarkStory(storyId: Int) async {
        await ensureLoaded()
        state.syncLog.bookmarks[String(storyId)] = FeedSyncLog.Mark(on: true, at: Date())
        shareSyncLog()
        if !state.bookmarkedStoryIds.contains(storyId) {
            state.bookmarkedStoryIds.append(storyId)
        }
        pruneState(now: Date())
        await persistCacheOnly()
    }

    public func unbookmarkStory(storyId: Int) async {
        await ensureLoaded()
        state.syncLog.bookmarks[String(storyId)] = FeedSyncLog.Mark(on: false, at: Date())
        shareSyncLog()
        state.bookmarkedStoryIds.removeAll { $0 == storyId }
        if state.reviewedStoryIds.contains(storyId) {
            state.reviewedStoryIds.removeAll { $0 == storyId }
            state.stories.removeAll { $0.id == storyId }
        }
        pruneState(now: Date())
        await persistCacheOnly()
    }

    /// Drops unbookmarked stories from an excluded sender. Bookmarked ones stay in the Bookmarked list.
    public func removeStories(fromSender senderKey: String) async {
        await ensureLoaded()
        let bookmarked = Set(state.bookmarkedStoryIds)
        state.stories.removeAll { story in
            !bookmarked.contains(story.id) && InterestProfileStore.senderKey(story.sender) == senderKey
        }
        pruneState(now: Date())
        await persistCacheOnly()
    }

    /// Legacy name — forwards to `markReviewed`.
    public func dismissStory(storyId: Int) async {
        await markReviewed(storyId: storyId)
    }

    // MARK: - Cross-device sync

    /// This device's read/bookmark log, for iCloud.
    func syncLogData() async -> Data? {
        await ensureLoaded()
        return Self.encodeLog(state.syncLog)
    }

    /// Merges another device's log and applies it. Returns the merged log when it holds something
    /// the remote copy lacked (so it can be shared back), else nil.
    func applySyncLog(_ data: Data) async -> Data? {
        await ensureLoaded()
        guard let remote = try? JSONDecoder().decode(FeedSyncLog.self, from: data) else { return nil }
        let merged = state.syncLog.merged(with: remote)
        guard merged != state.syncLog else {
            return nil
        }
        state.syncLog = merged

        var bookmarked = Set(state.bookmarkedStoryIds)
        for (key, mark) in merged.bookmarks {
            guard let id = Int(key) else { continue }
            if mark.on { bookmarked.insert(id) } else { bookmarked.remove(id) }
        }
        state.bookmarkedStoryIds = state.bookmarkedStoryIds.filter { bookmarked.contains($0) }
            + bookmarked.subtracting(state.bookmarkedStoryIds).sorted()
        let reviewedIds = Set(merged.reviewed.keys.compactMap(Int.init))
        state.stories.removeAll { reviewedIds.contains($0.id) && !bookmarked.contains($0.id) }
        state.reviewedStoryIds = Array(Set(state.reviewedStoryIds).union(reviewedIds.intersection(bookmarked))).sorted()
        // A story un-bookmarked after it was read goes away, as it does locally.
        state.reviewedStoryIds.removeAll { !bookmarked.contains($0) }

        pruneState(now: Date())
        await persistCacheOnly()
        await MainActor.run {
            NotificationCenter.default.post(name: .feedStateDidChangeFromCloud, object: nil)
        }
        let mergedData = Self.encodeLog(merged)
        return mergedData == data ? nil : mergedData
    }

    private func shareSyncLog() {
        guard let data = Self.encodeLog(state.syncLog) else { return }
        Task { @MainActor in
            SettingsCloudSync.shared.localDidChange(.feedState, data: data)
        }
    }

    static func encodeLog(_ log: FeedSyncLog) -> Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return try? encoder.encode(log)
    }

    public func invalidateAfterExternalFileChange() {
        didLoad = false
    }

    /// Removes persisted stories feed (e.g. full sign-out).
    public func clear() async {
        let url = appSupportURL().appendingPathComponent(fileName)
        try? FileManager.default.removeItem(at: url)
        state = StoriesFeedState(
            schemaVersion: Self.schemaVersion,
            stories: [],
            reviewedStoryIds: [],
            bookmarkedStoryIds: [],
            lastGeneratedAt: nil,
            promptStates: [:]
        )
        didLoad = false
    }

    private func ensureLoaded() async {
        guard !didLoad else { return }
        didLoad = true
        state = await loadFromDisk() ?? StoriesFeedState(
            schemaVersion: Self.schemaVersion,
            stories: [],
            reviewedStoryIds: [],
            bookmarkedStoryIds: [],
            lastGeneratedAt: nil,
            promptStates: [:]
        )
        pruneState(now: Date())
    }

    private func loadFromDisk() async -> StoriesFeedState? {
        let url = appSupportURL().appendingPathComponent(fileName)
        guard let data = try? Data(contentsOf: url) else {
            return nil
        }
        if let decoded = try? JSONDecoder().decode(StoriesFeedState.self, from: data) {
            var s = decoded
            if s.schemaVersion < Self.schemaVersion {
                s.schemaVersion = Self.schemaVersion
            }
            return s
        }
        if let v2 = try? JSONDecoder().decode(StoriesFeedStateV2.self, from: data) {
            return StoriesFeedState(
                schemaVersion: Self.schemaVersion,
                stories: v2.stories,
                reviewedStoryIds: [],
                bookmarkedStoryIds: [],
                lastGeneratedAt: nil,
                promptStates: v2.promptStates
            )
        }
        if let legacy = try? JSONDecoder().decode(LegacyStoriesFeedState.self, from: data) {
            let now = Date()
            var migrated: [Int: StoryPromptState] = [:]
            for emailId in legacy.promptedEmailIds {
                migrated[emailId] = StoryPromptState(
                    status: .succeeded,
                    attempts: 1,
                    lastAttemptAt: now,
                    lastSuccessAt: now,
                    lastError: nil,
                    cooldownUntil: nil
                )
            }
            return StoriesFeedState(
                schemaVersion: Self.schemaVersion,
                stories: legacy.stories,
                reviewedStoryIds: [],
                bookmarkedStoryIds: [],
                lastGeneratedAt: nil,
                promptStates: migrated
            )
        }
        return nil
    }

    private func persistCacheOnly() async {
        let url = appSupportURL().appendingPathComponent(fileName)
        do {
            let data = try JSONEncoder().encode(state)
            try data.write(to: url, options: .atomic)
        } catch {
            logError("Failed to persist stories feed: \(error)", category: "Settings")
        }
    }

    private func pruneState(now: Date) {
        let bookmarkedIds = Set(state.bookmarkedStoryIds)
        let rest = state.stories.filter { !bookmarkedIds.contains($0.id) }
        let bookmarked = state.stories.filter { bookmarkedIds.contains($0.id) }
        let cappedRest = rest.count > Self.maxStories ? Array(rest.suffix(Self.maxStories)) : rest
        state.stories = cappedRest + bookmarked

        let successCutoff = Calendar.current.date(byAdding: .day, value: -Self.successRetentionDays, to: now) ?? now
        state.syncLog.prune(before: successCutoff)
        let failureCutoff = Calendar.current.date(byAdding: .day, value: -Self.failureRetentionDays, to: now) ?? now
        state.promptStates = state.promptStates.filter { _, promptState in
            switch promptState.status {
            case .succeeded:
                guard let lastSuccessAt = promptState.lastSuccessAt else { return false }
                return lastSuccessAt >= successCutoff
            case .attempted, .failed:
                return promptState.lastAttemptAt >= failureCutoff
            }
        }
    }

    private func appSupportURL() -> URL {
        let fm = FileManager.default
        let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fm.urls(for: .documentDirectory, in: .userDomainMask).first!
        let dir = base.appendingPathComponent(appSupportFolderName, isDirectory: true)
        if !fm.fileExists(atPath: dir.path) {
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }
}
