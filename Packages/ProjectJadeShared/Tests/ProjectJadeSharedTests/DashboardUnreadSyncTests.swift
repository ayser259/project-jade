import XCTest
@testable import ProjectJadeShared

final class DashboardUnreadSyncTests: XCTestCase {
    private func makeUnreadItem(
        id: Int,
        gmailId: String,
        receivedAt: String,
        accountEmail: String = "user@example.com"
    ) -> EmailListItem {
        EmailListItem(
            id: id,
            gmail_id: gmailId,
            thread_id: "thread-\(gmailId)",
            subject: "Subject \(id)",
            sender: "sender@example.com",
            sender_name: "Sender",
            snippet: "Snippet",
            is_read: false,
            is_starred: false,
            labels: ["INBOX", "UNREAD"],
            received_at: receivedAt,
            account_email: accountEmail,
            marked_read_at: nil
        )
    }

    private func makeReadItem(
        id: Int,
        gmailId: String,
        receivedAt: String,
        accountEmail: String = "user@example.com"
    ) -> EmailListItem {
        EmailListItem(
            id: id,
            gmail_id: gmailId,
            thread_id: "thread-\(gmailId)",
            subject: "Read \(id)",
            sender: "sender@example.com",
            sender_name: "Sender",
            snippet: "Snippet",
            is_read: true,
            is_starred: false,
            labels: ["INBOX"],
            received_at: receivedAt,
            account_email: accountEmail,
            marked_read_at: nil
        )
    }

    func testMergeUnreadIntoAllEmails_includesBuriedUnreadNotInFirstInboxPage() {
        let recentRead = makeReadItem(id: 1, gmailId: "read-1", receivedAt: "2026-08-15T12:00:00.000Z")
        let buriedUnread = makeUnreadItem(id: 2, gmailId: "old-unread", receivedAt: "2026-01-01T08:00:00.000Z")

        let merged = CatchUpLoadSupport.mergeUnreadIntoAllEmails(
            inboxEmails: [recentRead],
            unreadEmails: [buriedUnread]
        )

        XCTAssertEqual(merged.count, 2)
        XCTAssertTrue(merged.contains(where: { $0.gmail_id == "old-unread" }))
    }

    func testDisplayUnreadCount_prefersGmailWhileLocalSyncIsPartial() {
        XCTAssertEqual(
            CatchUpLoadSupport.displayUnreadCount(localNonStarred: 50, gmailInboxUnread: 612),
            612
        )
        XCTAssertEqual(
            CatchUpLoadSupport.displayUnreadCount(localNonStarred: 612, gmailInboxUnread: 612),
            612
        )
    }

    func testAccumulateMessageRefs_supportsPaginatedUnreadListingBeyondFirstPage() {
        let page1 = (0..<500).map { GmailMessageReference(id: "m\($0)", threadId: "t\($0)") }
        let page2 = (500..<620).map { GmailMessageReference(id: "m\($0)", threadId: "t\($0)") }

        let accumulated = CatchUpLoadSupport.accumulateMessageRefs(
            pages: [page1, page2],
            maxTotal: CatchUpLoadSupport.defaultUnreadListingCap
        )

        XCTAssertEqual(accumulated.count, 620)
    }

    func testSeedMetadata_matchesDashboardUnreadSnapshot() {
        let buried = makeUnreadItem(id: 10, gmailId: "buried", receivedAt: "2026-01-01T08:00:00.000Z")
        let snapshot = DashboardDataSnapshot(
            timestamp: Date(),
            accounts: [],
            emails: [buried],
            allEmails: [buried],
            starredEmails: [],
            sentEmails: [],
            labels: []
        )

        let seeded = CatchUpLoadSupport.seedMetadata(
            from: snapshot,
            accountEmail: nil,
            allowedAccountEmails: ["user@example.com"]
        )

        XCTAssertEqual(seeded.count, 1)
        XCTAssertEqual(seeded[0].gmail_id, "buried")
    }

    func testLocalUnreadCount_excludesStarredUnread() {
        let emails = [
            makeUnreadItem(id: 1, gmailId: "m1", receivedAt: "2026-08-15T12:00:00.000Z"),
            EmailListItem(
                id: 2,
                gmail_id: "m2",
                thread_id: "t2",
                subject: "Starred",
                sender: "sender@example.com",
                sender_name: nil,
                snippet: "",
                is_read: false,
                is_starred: true,
                labels: ["INBOX", "UNREAD", "STARRED"],
                received_at: "2026-08-14T12:00:00.000Z",
                account_email: "user@example.com",
                marked_read_at: nil
            ),
        ]

        XCTAssertEqual(CatchUpLoadSupport.localUnreadCount(for: "user@example.com", in: emails), 1)
    }

    func testMarkingEmailsRead_clearsOnlyTheTargetAccount() {
        let targetUnread = makeUnreadItem(id: 1, gmailId: "m1", receivedAt: "2026-08-15T12:00:00.000Z")
        let otherAccount = makeUnreadItem(
            id: 2,
            gmailId: "m2",
            receivedAt: "2026-08-15T11:00:00.000Z",
            accountEmail: "other@example.com"
        )
        let alreadyRead = makeReadItem(id: 3, gmailId: "m3", receivedAt: "2026-08-15T10:00:00.000Z")
        let starredUnread = EmailListItem(
            id: 4,
            gmail_id: "m4",
            thread_id: "t4",
            subject: "Starred",
            sender: "sender@example.com",
            sender_name: nil,
            snippet: "",
            is_read: false,
            is_starred: true,
            labels: ["INBOX", "UNREAD", "STARRED"],
            received_at: "2026-08-14T12:00:00.000Z",
            account_email: "user@example.com",
            marked_read_at: nil
        )

        let updated = CatchUpLoadSupport.markingEmailsRead(
            [targetUnread, otherAccount, alreadyRead, starredUnread],
            accountEmail: "User@example.com"
        )

        XCTAssertTrue(updated[0].is_read)
        XCTAssertFalse(updated[0].labels.contains("UNREAD"))
        XCTAssertFalse(updated[1].is_read)
        XCTAssertTrue(updated[2].is_read)
        XCTAssertTrue(updated[3].is_read)
        XCTAssertTrue(updated[3].is_starred)
        XCTAssertFalse(updated[3].labels.contains("UNREAD"))
        XCTAssertTrue(updated[3].labels.contains("STARRED"))
    }

    func testZeroingGmailUnreadCount_onlyUpdatesMatchingAccount() {
        let accounts = [
            EmailAccount(
                id: 1,
                email: "user@example.com",
                is_active: true,
                last_sync: nil,
                created_at: "2026-01-01T00:00:00Z",
                email_count: 10,
                gmail_unread_count: 40
            ),
            EmailAccount(
                id: 2,
                email: "other@example.com",
                is_active: true,
                last_sync: nil,
                created_at: "2026-01-01T00:00:00Z",
                email_count: 3,
                gmail_unread_count: 7
            ),
        ]

        let updated = CatchUpLoadSupport.zeroingGmailUnreadCount(accounts, accountEmail: "user@example.com")

        XCTAssertEqual(updated[0].gmail_unread_count, 0)
        XCTAssertEqual(updated[1].gmail_unread_count, 7)
    }

    func testChunkedIds_splitsAtBatchSize() {
        let ids = (0..<2500).map { "m\($0)" }
        let chunks = CatchUpLoadSupport.chunkedIds(ids, size: CatchUpLoadSupport.markAllReadBatchSize)
        XCTAssertEqual(chunks.count, 3)
        XCTAssertEqual(chunks[0].count, 1000)
        XCTAssertEqual(chunks[1].count, 1000)
        XCTAssertEqual(chunks[2].count, 500)
    }
}
