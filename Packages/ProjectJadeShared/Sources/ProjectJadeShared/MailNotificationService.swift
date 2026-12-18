import Foundation
import UserNotifications
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// Notification preferences (persisted in `UserDefaults`). The master switch is `FeatureFlagsStore.isNotificationsEnabled`.
public struct MailNotificationPreferences: Codable, Sendable, Equatable {
    /// Notify for new unread mail from people (Primary, not newsletters or no-reply senders).
    public var importantMail: Bool = true
    /// Show the count of important unread mail on the app icon.
    public var badge: Bool = true
    /// Daily "time to catch up" reminder at `dailyReminderHour`.
    public var dailyReminder: Bool = true
    public var dailyReminderHour: Int = 8
    /// No banners or sounds between these hours (local time). Mail is still counted for the badge.
    public var quietHoursEnabled: Bool = true
    public var quietStartHour: Int = 22
    public var quietEndHour: Int = 7

    public init() {}

    public func isQuiet(at date: Date, calendar: Calendar = .current) -> Bool {
        guard quietHoursEnabled, quietStartHour != quietEndHour else { return false }
        let hour = calendar.component(.hour, from: date)
        if quietStartHour < quietEndHour {
            return hour >= quietStartHour && hour < quietEndHour
        }
        return hour >= quietStartHour || hour < quietEndHour
    }

    private static let key = "notifications.preferences.v1"

    public static func load(_ defaults: UserDefaults = .standard) -> MailNotificationPreferences {
        guard let data = defaults.data(forKey: key),
              let prefs = try? JSONDecoder().decode(MailNotificationPreferences.self, from: data) else {
            return MailNotificationPreferences()
        }
        return prefs
    }

    public func save(_ defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(self) {
            defaults.set(data, forKey: Self.key)
        }
    }
}

/// Local notifications for new important mail, the app badge and a daily reminder.
///
/// No push server is needed (Jade has no APNs setup yet): the app checks for mail on its own
/// via iOS background app refresh and a timer on Mac, and every in-app refresh runs through `process(snapshot:)`.
public actor MailNotificationService {
    public static let shared = MailNotificationService()

    public static let backgroundRefreshIdentifier = "com.projectjade.mail.refresh"
    private static let lastSeenKey = "notifications.lastSeenReceivedAt.v1"
    private static let notifiedIdsKey = "notifications.notifiedGmailIds.v1"
    private static let dailyReminderId = "jade.daily.reminder"
    private static let maxIndividualBanners = 3

    private var center: UNUserNotificationCenter { UNUserNotificationCenter.current() }

    // MARK: - Permission

    /// Asks for permission (shows the system prompt the first time). Returns whether alerts are allowed.
    @discardableResult
    public func requestAuthorization() async -> Bool {
        do {
            return try await center.requestAuthorization(options: [.alert, .sound, .badge])
        } catch {
            logWarning("Notification permission request failed: \(error.localizedDescription)", category: "Notifications")
            return false
        }
    }

    public func authorizationStatus() async -> UNAuthorizationStatus {
        await center.notificationSettings().authorizationStatus
    }

    // MARK: - New mail

    /// Called after every inbox refresh (foreground, background or Mac timer).
    /// The first run only records a baseline, so turning notifications on never floods old mail.
    public func process(snapshot: DashboardDataSnapshot, now: Date = Date()) async {
        // Read state lives in Gmail, so every device's refresh sees mail read anywhere and clears it here.
        await clearDeliveredNoLongerUnread(snapshot: snapshot)
        guard FeatureFlagsStore.notificationsEnabledSnapshot else { return }
        let prefs = MailNotificationPreferences.load()

        if prefs.badge {
            try? await center.setBadgeCount(snapshot.allEmails.filter(Self.isImportantUnread).count)
        }
        await announceNew(among: snapshot.allEmails, prefs: prefs, now: now)
    }

    /// Quick new-mail check for background wake-ups on iOS (silent push from the relay, background app refresh).
    /// iOS gives the app about 30 seconds there, far too little for a full inbox sync (hundreds of requests per
    /// account), so the banners never got posted. This only lists the newest unread inbox mail of each account
    /// and fetches the few messages not announced yet: a handful of requests. The full sync runs on next open.
    public func checkForNewMail(now: Date = Date()) async {
        guard FeatureFlagsStore.notificationsEnabledSnapshot else { return }
        let prefs = MailNotificationPreferences.load()
        let gmail = GmailAPIService.shared
        let notified = Set(UserDefaults.standard.stringArray(forKey: Self.notifiedIdsKey) ?? [])

        var recent: [EmailListItem] = []
        for account in gmail.getAllAccounts() {
            do {
                let (refs, _) = try await gmail.listMessages(
                    for: account,
                    query: "is:unread in:inbox newer_than:2d",
                    maxResults: 20,
                    fields: "messages(id),nextPageToken"
                )
                let ids = refs.map(\.id).filter { !notified.contains($0) }
                guard !ids.isEmpty else { continue }
                let messages = try await gmail.batchGetMessagesMetadata(for: account, messageIds: ids)
                recent += messages.map {
                    gmail.parseEmailListItem(from: $0, accountEmail: account.email, emailId: gmail.getEmailId(for: $0.id))
                }
            } catch {
                logWarning("Background mail check failed for an account: \(error.localizedDescription)", category: "Notifications")
            }
        }

        if prefs.badge, let cached = await DashboardDataManager.shared.loadCachedSnapshot() {
            // The last full sync's count plus anything new since; the next full sync corrects it.
            let known = Set(cached.allEmails.filter(Self.isImportantUnread).map(\.gmail_id))
            let added = recent.filter { Self.isImportantUnread($0) && !known.contains($0.gmail_id) }
            try? await center.setBadgeCount(known.count + added.count)
        }
        await announceNew(among: recent, prefs: prefs, now: now)
    }

    /// Posts banners for important unread mail newer than the last mail seen, once per message.
    /// The first run only records a baseline, so turning notifications on never floods old mail.
    private func announceNew(among emails: [EmailListItem], prefs: MailNotificationPreferences, now: Date) async {
        let defaults = UserDefaults.standard
        let lastSeen = defaults.object(forKey: Self.lastSeenKey) as? Date
        let newestReceived = emails
            .compactMap { EmailListItemDisplay.parseReceivedAt($0.received_at) }
            .max()
        if let newestReceived, newestReceived > (lastSeen ?? .distantPast) {
            defaults.set(newestReceived, forKey: Self.lastSeenKey)
        }
        guard let lastSeen, prefs.importantMail else { return }

        var notified = Set(defaults.stringArray(forKey: Self.notifiedIdsKey) ?? [])
        let fresh = emails.filter(Self.isImportantUnread).filter { email in
            guard !notified.contains(email.gmail_id),
                  let date = EmailListItemDisplay.parseReceivedAt(email.received_at) else { return false }
            return date > lastSeen
        }
        guard !fresh.isEmpty else { return }

        // Nothing to announce while the person is looking at the app; just advance the baseline.
        let appIsActive = await Self.isAppActive()
        if !appIsActive && !prefs.isQuiet(at: now) {
            await deliver(fresh)
        }

        notified.formUnion(fresh.map(\.gmail_id))
        defaults.set(Array(notified.suffix(500)), forKey: Self.notifiedIdsKey)
    }

    private func deliver(_ emails: [EmailListItem]) async {
        let sorted = emails.sorted { $0.received_at > $1.received_at }
        if sorted.count <= Self.maxIndividualBanners {
            for email in sorted {
                let content = UNMutableNotificationContent()
                content.title = email.sender_name?.isEmpty == false ? email.sender_name! : email.sender
                content.subtitle = EmailListItemDisplay.subjectDisplay(for: email)
                content.body = String(email.snippet.prefix(180))
                content.sound = .default
                content.threadIdentifier = email.account_email
                content.userInfo = ["gmail_id": email.gmail_id, "account_email": email.account_email]
                await add(id: "mail.\(email.gmail_id)", content: content)
            }
            return
        }

        var names: [String] = []
        for email in sorted {
            let name = email.sender_name?.isEmpty == false ? email.sender_name! : email.sender
            if !names.contains(name) { names.append(name) }
        }
        let content = UNMutableNotificationContent()
        content.title = "\(sorted.count) new emails"
        content.body = names.count <= 2
            ? "From \(names.joined(separator: " and "))"
            : "From \(names.prefix(2).joined(separator: ", ")) and \(names.count - 2) other\(names.count - 2 == 1 ? "" : "s")"
        content.sound = .default
        content.threadIdentifier = "jade.mail.summary"
        await add(id: "mail.summary.\(Int(Date().timeIntervalSince1970))", content: content)
    }

    /// Removes banners for these messages (read on this device).
    public func clearDelivered(gmailIds: [String]) async {
        guard !gmailIds.isEmpty else { return }
        center.removeDeliveredNotifications(withIdentifiers: gmailIds.map { "mail.\($0)" })
    }

    /// Removes banners for mail that is no longer unread in the inbox, and the "N new emails" summary
    /// once none of that mail is still unread.
    func clearDeliveredNoLongerUnread(snapshot: DashboardDataSnapshot) async {
        let delivered = await center.deliveredNotifications()
        guard !delivered.isEmpty else { return }
        let stillUnread = Set(snapshot.allEmails.filter { !$0.is_read }.map(\.gmail_id))
        var stale: [String] = []
        for note in delivered {
            let id = note.request.identifier
            if id.hasPrefix("mail.summary.") {
                if stillUnread.isEmpty || snapshot.allEmails.filter(Self.isImportantUnread).isEmpty { stale.append(id) }
            } else if id.hasPrefix("mail."), let gmailId = note.request.content.userInfo["gmail_id"] as? String,
                      !stillUnread.contains(gmailId) {
                stale.append(id)
            }
        }
        if !stale.isEmpty {
            center.removeDeliveredNotifications(withIdentifiers: stale)
        }
    }

    private func add(id: String, content: UNMutableNotificationContent) async {
        do {
            try await center.add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
        } catch {
            logWarning("Could not schedule notification: \(error.localizedDescription)", category: "Notifications")
        }
    }

    /// Unread mail that looks like it came from a person: Primary category, not a bulk/no-reply sender.
    static func isImportantUnread(_ email: EmailListItem) -> Bool {
        guard !email.is_read else { return false }
        let labels = Set(email.labels.map { $0.uppercased() })
        if labels.contains("SPAM") || labels.contains("TRASH") || labels.contains("SENT") { return false }
        return !MailboxAnalysisEngine.isBulk(email)
    }

    // MARK: - Launch

    /// Called once per launch. Notifications used to stay off until found in Settings, so most people never got any.
    /// The first time, this asks for permission and turns them on if allowed. Every launch it re-applies preferences,
    /// so the daily reminder is always scheduled. Returns whether notifications are on.
    @discardableResult
    public func prepareOnLaunch() async -> Bool {
        let neverChosen = UserDefaults.standard.object(forKey: "settings.feature.notificationsEnabled") == nil
        if neverChosen {
            let status = await authorizationStatus()
            let allowed: Bool
            switch status {
            case .notDetermined: allowed = await requestAuthorization()
            case .denied: allowed = false
            default: allowed = true
            }
            await MainActor.run { FeatureFlagsStore.shared.isNotificationsEnabled = allowed }
        }
        await applyPreferences()
        return FeatureFlagsStore.notificationsEnabledSnapshot
    }

    // MARK: - Daily reminder and settings changes

    /// Re-applies preferences: (re)schedules the daily reminder, clears the badge when turned off.
    public func applyPreferences() async {
        let enabled = FeatureFlagsStore.notificationsEnabledSnapshot
        let prefs = MailNotificationPreferences.load()

        center.removePendingNotificationRequests(withIdentifiers: [Self.dailyReminderId])
        if !enabled || !prefs.badge {
            try? await center.setBadgeCount(0)
        }
        guard enabled, prefs.dailyReminder else { return }

        let content = UNMutableNotificationContent()
        content.title = "Time to catch up"
        content.body = "Open Jade to clear your inbox and see today's brief."
        content.sound = .default
        var components = DateComponents()
        components.hour = prefs.dailyReminderHour
        components.minute = 0
        let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: true)
        do {
            try await center.add(UNNotificationRequest(identifier: Self.dailyReminderId, content: content, trigger: trigger))
        } catch {
            logWarning("Could not schedule daily reminder: \(error.localizedDescription)", category: "Notifications")
        }
    }

    /// Turning notifications off removes anything pending and resets the baseline for the next time they're turned on.
    public func disable() async {
        center.removeAllPendingNotificationRequests()
        center.removeAllDeliveredNotifications()
        try? await center.setBadgeCount(0)
        UserDefaults.standard.removeObject(forKey: Self.lastSeenKey)
        UserDefaults.standard.removeObject(forKey: Self.notifiedIdsKey)
    }

    @MainActor
    private static func isAppActive() -> Bool {
        #if canImport(UIKit) && !os(watchOS)
        return UIApplication.shared.applicationState == .active
        #elseif canImport(AppKit)
        return NSApplication.shared.isActive
        #else
        return false
        #endif
    }
}
