import Foundation

public extension Notification.Name {
    static let accountAdded = Notification.Name("AccountAdded")
    /// Local email / dashboard caches were cleared.
    static let cacheCleared = Notification.Name("CacheCleared")
    /// Daily inbox metrics file was updated (refresh or catch-up session).
    static let inboxMetricsDidUpdate = Notification.Name("InboxMetricsDidUpdate")
}
