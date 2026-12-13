import Foundation

public extension Notification.Name {
    static let accountAdded = Notification.Name("AccountAdded")
    /// Feed reads/bookmarks changed because of another device.
    static let feedStateDidChangeFromCloud = Notification.Name("FeedStateDidChangeFromCloud")
    /// Local email / dashboard caches were cleared.
    static let cacheCleared = Notification.Name("CacheCleared")
    /// Daily inbox metrics file was updated (refresh or catch-up session).
    static let inboxMetricsDidUpdate = Notification.Name("InboxMetricsDidUpdate")
}
