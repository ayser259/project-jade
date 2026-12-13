import XCTest
@testable import ProjectJadeShared

final class MailNotificationTests: XCTestCase {
    private func date(hour: Int) -> Date {
        Calendar.current.date(bySettingHour: hour, minute: 30, second: 0, of: Date())!
    }

    func testQuietHoursWrapPastMidnight() {
        var prefs = MailNotificationPreferences()
        prefs.quietHoursEnabled = true
        prefs.quietStartHour = 22
        prefs.quietEndHour = 7
        XCTAssertTrue(prefs.isQuiet(at: date(hour: 23)))
        XCTAssertTrue(prefs.isQuiet(at: date(hour: 3)))
        XCTAssertFalse(prefs.isQuiet(at: date(hour: 7)))
        XCTAssertFalse(prefs.isQuiet(at: date(hour: 12)))
    }

    func testQuietHoursSameDayAndDisabled() {
        var prefs = MailNotificationPreferences()
        prefs.quietStartHour = 12
        prefs.quietEndHour = 14
        XCTAssertTrue(prefs.isQuiet(at: date(hour: 13)))
        XCTAssertFalse(prefs.isQuiet(at: date(hour: 15)))
        prefs.quietHoursEnabled = false
        XCTAssertFalse(prefs.isQuiet(at: date(hour: 13)))
    }

    func testImportantUnreadSkipsBulkAndRead() {
        func item(_ sender: String, read: Bool, labels: [String]) -> EmailListItem {
            EmailListItem(id: 1, gmail_id: "g", thread_id: "t", subject: "s", sender: sender, sender_name: nil,
                          snippet: "", is_read: read, is_starred: false, labels: labels,
                          received_at: "2026-12-01T10:00:00.000Z", account_email: "me@example.com", marked_read_at: nil)
        }
        XCTAssertTrue(MailNotificationService.isImportantUnread(item("bob@example.com", read: false, labels: ["INBOX", "UNREAD"])))
        XCTAssertFalse(MailNotificationService.isImportantUnread(item("bob@example.com", read: true, labels: ["INBOX"])))
        XCTAssertFalse(MailNotificationService.isImportantUnread(item("no-reply@shop.example", read: false, labels: ["INBOX"])))
        XCTAssertFalse(MailNotificationService.isImportantUnread(item("bob@example.com", read: false, labels: ["INBOX", "CATEGORY_PROMOTIONS"])))
    }
}
