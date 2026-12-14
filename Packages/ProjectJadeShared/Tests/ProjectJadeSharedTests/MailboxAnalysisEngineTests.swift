import XCTest
@testable import ProjectJadeShared

final class MailboxAnalysisEngineTests: XCTestCase {
    private let iso: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    private func makeItem(
        id: Int,
        sender: String,
        name: String,
        isRead: Bool,
        labels: [String] = ["INBOX"],
        daysAgo: Double,
        now: Date
    ) -> EmailListItem {
        EmailListItem(
            id: id,
            gmail_id: "m\(id)",
            thread_id: "t\(id)",
            subject: "Subject \(id)",
            sender: sender,
            sender_name: name,
            snippet: "",
            is_read: isRead,
            is_starred: false,
            labels: labels,
            received_at: iso.string(from: now.addingTimeInterval(-daysAgo * 86_400)),
            account_email: "user@example.com",
            marked_read_at: nil
        )
    }

    func testAnalyzeFindsUnsubscribeCandidatesAndPeopleWaiting() {
        let now = Date()
        var emails: [EmailListItem] = []
        // Bulk sender, 5 emails, never opened.
        for i in 0..<5 {
            emails.append(makeItem(id: i, sender: "deals@shop.example", name: "Shop", isRead: false,
                                   labels: ["INBOX", "CATEGORY_PROMOTIONS"], daysAgo: Double(i), now: now))
        }
        // A person with one unread and one read message.
        emails.append(makeItem(id: 10, sender: "Bob <bob@example.com>", name: "Bob", isRead: false, daysAgo: 1, now: now))
        emails.append(makeItem(id: 11, sender: "bob@example.com", name: "Bob", isRead: true, daysAgo: 9, now: now))
        // Outside the window: ignored.
        emails.append(makeItem(id: 12, sender: "old@example.com", name: "Old", isRead: false, daysAgo: 45, now: now))

        let analysis = MailboxAnalysisEngine.analyze(emails, windowDays: 30, now: now)

        XCTAssertEqual(analysis.totalEmails, 7)
        XCTAssertEqual(analysis.unreadEmails, 6)
        XCTAssertEqual(analysis.uniqueSenders, 2)
        XCTAssertEqual(analysis.unsubscribeCandidates.map(\.email), ["deals@shop.example"])
        XCTAssertEqual(analysis.waitingOnYou.map(\.email), ["bob@example.com"])
        XCTAssertEqual(analysis.topSenders.first?.total, 5)
        XCTAssertEqual(analysis.dailyVolume.count, 14)
        XCTAssertEqual(analysis.lastSevenDays, 6)
        XCTAssertEqual(analysis.previousSevenDays, 1)
        XCTAssertEqual(analysis.categories.first { $0.name == "Promotions" }?.count, 5)
    }

    func testEmptyInbox() {
        let analysis = MailboxAnalysisEngine.analyze([], now: Date())
        XCTAssertTrue(analysis.isEmpty)
        XCTAssertNil(analysis.weekOverWeekChange)
    }

    func testPromptFactsContainNoAddresses() {
        let now = Date()
        let emails = [makeItem(id: 1, sender: "carol@example.com", name: "Carol", isRead: false, daysAgo: 1, now: now)]
        let facts = MailboxAnalysisEngine.promptFacts(for: MailboxAnalysisEngine.analyze(emails, now: now))
        XCTAssertTrue(facts.contains("Carol"))
        XCTAssertFalse(facts.contains("carol@example.com"))
    }
}
