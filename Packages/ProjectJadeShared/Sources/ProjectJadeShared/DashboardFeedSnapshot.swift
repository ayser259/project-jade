//
//  DashboardFeedSnapshot.swift
//  ProjectJadeShared
//
//  What the Dashboard's Feed section shows, loaded from StoriesFeedStore.
//

import Foundation

public enum DashboardFeedFilter: String, CaseIterable, Hashable, Sendable {
    case new = "New"
    case saved = "Saved"
}

public struct DashboardFeedSnapshot: Sendable {
    /// Newest unreviewed story per sender, newest sender first (matches the Feed screen).
    public var newStories: [InsightCard]
    /// Bookmarked stories, newest first.
    public var savedStories: [InsightCard]
    public var bookmarkedIds: Set<Int>
    /// All unreviewed stories.
    public var totalNewCount: Int

    public static let empty = DashboardFeedSnapshot(newStories: [], savedStories: [], bookmarkedIds: [], totalNewCount: 0)

    public init(newStories: [InsightCard], savedStories: [InsightCard], bookmarkedIds: Set<Int>, totalNewCount: Int) {
        self.newStories = newStories
        self.savedStories = savedStories
        self.bookmarkedIds = bookmarkedIds
        self.totalNewCount = totalNewCount
    }

    public static func load(store: StoriesFeedStore = .shared) async -> DashboardFeedSnapshot {
        let all = await store.stories()
        let saved = await store.bookmarkedStories()
        let bookmarked = await store.bookmarkedStoryIdSet()
        let newestPerSender = SenderStoryGroup.groups(from: all).compactMap(\.stories.first)
        return DashboardFeedSnapshot(
            newStories: newestPerSender,
            savedStories: Array(saved.reversed()),
            bookmarkedIds: bookmarked,
            totalNewCount: all.count
        )
    }

    public func stories(for filter: DashboardFeedFilter) -> [InsightCard] {
        filter == .new ? newStories : savedStories
    }

    /// Stories left in the Feed after the Dashboard shows `shown` of them.
    public func remainingCount(afterShowing shown: Int, filter: DashboardFeedFilter) -> Int {
        let total = filter == .new ? totalNewCount : savedStories.count
        return max(total - shown, 0)
    }
}

public enum DashboardFeedActions {
    public static func toggleBookmark(_ story: InsightCard, isBookmarked: Bool, store: StoriesFeedStore = .shared) async {
        if isBookmarked {
            await store.unbookmarkStory(storyId: story.id)
        } else {
            await store.bookmarkStory(storyId: story.id)
        }
    }

    public static func markRead(_ story: InsightCard, store: StoriesFeedStore = .shared) async {
        await store.markReviewed(storyId: story.id)
    }

    /// Received date of the story's source email, if it is in the given list.
    public static func receivedAt(for story: InsightCard, in emails: [EmailListItem]) -> Date? {
        guard let email = emails.first(where: { $0.id == story.emailId }) else { return nil }
        return EmailListItemDisplay.parseReceivedAt(email.received_at)
    }
}
