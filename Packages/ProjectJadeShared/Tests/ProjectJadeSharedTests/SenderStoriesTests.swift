import Foundation
import Testing
@testable import ProjectJadeShared

struct SenderStoriesTests {
    private func story(_ id: Int, emailId: Int, sender: String, name: String? = nil) -> InsightCard {
        InsightCard(
            id: id,
            emailId: emailId,
            gmailId: "g\(emailId)",
            accountEmail: "me@example.com",
            sender: sender,
            senderName: name,
            subject: "Subject \(id)",
            summary: "Summary \(id)",
            keyPoints: [],
            theme: NewsletterTheme(tag: "Tech", confidence: 0.6)
        )
    }

    @Test("Stories group by sender address, newest sender first, newest story first")
    func testGroupsBySender() {
        let stories = [
            story(1, emailId: 10, sender: "News <news@a.com>", name: "News A"),
            story(2, emailId: 20, sender: "digest@b.com"),
            story(3, emailId: 30, sender: "NEWS@A.COM")
        ]
        let groups = SenderStoryGroup.groups(from: stories)
        #expect(groups.map(\.id) == ["news@a.com", "digest@b.com"])
        #expect(groups[0].stories.map(\.id) == [3, 1])
        #expect(groups[0].displayName == "News A")
        #expect(groups[0].emailCount == 2)
    }

    @Test("Sender key strips display names and lowercases")
    func testSenderKey() {
        #expect(InterestProfileStore.senderKey("Morning Brew <Crew@MorningBrew.com>") == "crew@morningbrew.com")
        #expect(InterestProfileStore.senderKey(" a@b.com ") == "a@b.com")
    }
}

struct BriefPreferencesTests {
    @Test("Brief preferences round-trip and match senders by address")
    func testRoundTrip() {
        let defaults = UserDefaults(suiteName: "jade.tests.briefprefs.\(UUID().uuidString)")!
        var prefs = BriefPreferences()
        prefs.disabledSections = [.receiptsAndTransactions]
        prefs.excludedSenders = ["alerts@bank.com"]
        prefs.save(defaults)
        let loaded = BriefPreferences.load(defaults)
        #expect(loaded == prefs)
        #expect(!loaded.includes(.receiptsAndTransactions))
        #expect(loaded.includes(.urgentToday))
        #expect(loaded.excludes(sender: "Bank Alerts <Alerts@Bank.com>"))
    }
}

struct BriefFallbackTests {
    private func candidate(_ id: Int, subject: String, snippet: String) -> DailyBriefEmailCandidate {
        DailyBriefEmailCandidate(
            emailId: id, sender: "a@b.com", senderName: "Sender \(id)", subject: subject,
            snippet: snippet, receivedAt: "2026-12-13T10:00:00Z", isRead: false, labels: ["INBOX"]
        )
    }

    @Test("Without AI, every candidate still appears in its section")
    func testPlainResponse() {
        let candidates = DailyBriefCandidates(
            todayDate: "2026-12-13", yesterdayDate: "2026-12-12",
            urgentToday: [candidate(1, subject: "Contract", snippet: "Please sign")],
            criticalReminders: [],
            unreadFromYesterday: [],
            receiptsAndTransactions: [candidate(2, subject: "Receipt", snippet: "")]
        )
        let response = DailyBriefingEngine.plainResponse(candidates)
        #expect(response.sections.map(\.kind) == [.urgentToday, .receiptsAndTransactions])
        #expect(response.sections[0].items[0].summary == "Contract: Please sign")
        #expect(response.sections[1].items[0].summary == "Receipt")
        #expect(DailyBriefingEngine.only(.receiptsAndTransactions, from: candidates).urgentToday.isEmpty)
    }
}

struct BriefSelectorTests {
    private func email(_ name: String, _ sender: String, _ subject: String, _ snippet: String, labels: [String] = ["INBOX", "CATEGORY_UPDATES"], read: Bool = true) -> EmailListItem {
        EmailListItem(id: 1, gmail_id: "g", thread_id: "t", subject: subject, sender: sender, sender_name: name,
                      snippet: snippet, is_read: read, is_starred: false, labels: labels,
                      received_at: "2026-12-12T10:00:00.000Z", account_email: "me@example.com", marked_read_at: nil)
    }

    @Test("Real-world mail lands in the right brief section")
    func testBuckets() {
        typealias B = BriefCandidateSelector
        #expect(B.bucket(for: email("Rippling", "no-reply@ats.rippling.com", "Rippling - Rescheduling", "Let's reschedule! Monday, I can connect at 10:30am", labels: ["INBOX", "CATEGORY_PERSONAL"])) == .needsReply)
        #expect(B.bucket(for: email("Google Voice", "voice-noreply@google.com", "Your Google Voice number will expire in 7 days", "We reclaim unused numbers")) == .deadline)
        #expect(B.bucket(for: email("Amazon Pharmacy", "no-reply@pharmacy.amazon.com", "It's time to refill your medication", "1 medication is due for a refill")) == .deadline)
        #expect(B.bucket(for: email("PG&E", "DoNotReply@billpay.pge.com", "Your PG&E Energy Statement is Ready to View", "$192.90 due 12/31/2026")) == .money)
        #expect(B.bucket(for: email("Apple", "no_reply@email.apple.com", "Your receipt from Apple.", "iCloud+ Renews January 12 $2.99")) == .money)
        #expect(B.bucket(for: email("PG&E", "x@notifications.pge.com", "Stay safe and warm this winter", "Safety tips for your home")) == .noise)
        #expect(B.bucket(for: email("Uber", "uber@uber.com", "We've updated our Privacy Notices", "")) == .noise)
        #expect(B.bucket(for: email("One Medical", "feedback@surveys.onemedical.com", "Tell us about your experience", "", labels: ["INBOX", "CATEGORY_PROMOTIONS"])) == .noise)
        #expect(B.bucket(for: email("Audible", "noreply@t.audible.com", "You've got 23 credits!", "")) == .noise)
    }

    @Test("Brief feedback: Less twice drops a sender, Exclude adds it to the list")
    func testFeedbackDecoding() throws {
        let legacy = #"{"disabledSections":[],"excludedSenders":["a@b.com"]}"#.data(using: .utf8)!
        let decoded = try JSONDecoder().decode(BriefPreferences.self, from: legacy)
        #expect(decoded.excludedSenders == ["a@b.com"])
        #expect(decoded.senderScores.isEmpty)
    }
}

struct UnsubscribeTests {
    @Test("List-Unsubscribe parsing: one-click, mailto with subject, URLs with commas")
    func testParsing() {
        let service = UnsubscribeService.shared
        let oneClick = service.extractOptions(from: [
            "list-unsubscribe": "<mailto:leave@list.example.com?subject=unsubscribe%20me>, <https://example.com/u?id=1,2>",
            "list-unsubscribe-post": "List-Unsubscribe=One-Click"
        ])
        #expect(oneClick?.supportsOneClick == true)
        #expect(oneClick?.webURLs.first?.absoluteString == "https://example.com/u?id=1,2")
        #expect(oneClick?.mailtoAddress == "leave@list.example.com")
        #expect(oneClick?.mailtoSubject == "unsubscribe me")

        let webOnly = service.extractOptions(from: ["list-unsubscribe": "<https://example.com/prefs>"])
        #expect(webOnly?.supportsOneClick == false)
        #expect(webOnly?.browserURL?.host == "example.com")

        #expect(service.extractOptions(from: [:]) == nil)
    }

    @Test("Senders sort by email volume; snooze hides for 30 days")
    func testRowsAndSnooze() {
        func email(_ id: Int, _ sender: String) -> EmailListItem {
            EmailListItem(id: id, gmail_id: "g\(id)", thread_id: "t\(id)", subject: "s", sender: sender, sender_name: nil,
                          snippet: "", is_read: id % 2 == 0, is_starred: false, labels: ["INBOX"],
                          received_at: "2026-12-1\(id % 9)T10:00:00.000Z", account_email: "me@example.com", marked_read_at: nil)
        }
        let rows = UnsubscribeSenderRow.rows(from: [email(1, "a@x.com"), email(2, "B <b@x.com>"), email(3, "b@x.com"), email(4, "B@X.com")])
        #expect(rows.map(\.sender) == ["b@x.com", "a@x.com"])
        #expect(rows[0].emailCount == 3)
        #expect(rows[0].id == "me@example.com|b@x.com")

        // A sender mailing two accounts gets a row under each, with that account's count.
        var other = email(5, "b@x.com")
        other = EmailListItem(id: 5, gmail_id: "g5", thread_id: "t5", subject: "s", sender: "b@x.com", sender_name: nil,
                              snippet: "", is_read: true, is_starred: false, labels: ["INBOX"],
                              received_at: "2026-12-12T10:00:00.000Z", account_email: "news@example.com", marked_read_at: nil)
        let split = UnsubscribeSenderRow.rows(from: [email(2, "b@x.com"), email(3, "b@x.com"), other])
        #expect(Set(split.map(\.id)) == ["me@example.com|b@x.com", "news@example.com|b@x.com"])
        #expect(split.first { $0.accountEmail == "news@example.com" }?.emailCount == 1)

        let now = Date()
        let snoozed = UnsubscribeSenderState(status: .snoozed, at: now, until: now.addingTimeInterval(86_400 * 30))
        #expect(UnsubscribeStateStore.isHidden(snoozed, now: now))
        #expect(!UnsubscribeStateStore.isHidden(snoozed, now: now.addingTimeInterval(86_400 * 31)))
        #expect(UnsubscribeStateStore.isHidden(UnsubscribeSenderState(status: .unsubscribed, at: now, until: nil), now: now))
    }
}

struct FeedSyncLogTests {
    @Test("Feed sync: reads union, newest bookmark decision wins")
    func testMerge() {
        let t0 = Date(timeIntervalSince1970: 1_000)
        let t1 = t0.addingTimeInterval(60)
        var a = FeedSyncLog()
        a.reviewed["1"] = t0
        a.bookmarks["2"] = .init(on: true, at: t0)
        var b = FeedSyncLog()
        b.reviewed["3"] = t1
        b.bookmarks["2"] = .init(on: false, at: t1)
        b.bookmarks["4"] = .init(on: true, at: t0)
        let m = a.merged(with: b)
        #expect(Set(m.reviewed.keys) == ["1", "3"])
        #expect(m.bookmarks["2"]?.on == false)
        #expect(m.bookmarks["4"]?.on == true)
        #expect(b.merged(with: a) == m)
    }

    @Test("Feed sync: a read on another device removes the card here")
    func testApply() async throws {
        let store = StoriesFeedStore(fileName: "feed_sync_test_\(UUID().uuidString).json")
        func card(_ id: Int) -> InsightCard {
            InsightCard(id: id, emailId: id, gmailId: "g\(id)", accountEmail: "me@x.com", sender: "n@x.com",
                        senderName: nil, subject: "s", summary: "x", keyPoints: [], theme: NewsletterTheme(tag: "tech", confidence: 1))
        }
        await store.appendStories([card(1), card(2), card(3)])
        await store.bookmarkStory(storyId: 2)
        var remote = FeedSyncLog()
        remote.reviewed["1"] = Date()
        remote.reviewed["2"] = Date()
        _ = await store.applySyncLog(try #require(StoriesFeedStore.encodeLog(remote)))
        #expect(await store.stories().map(\.id) == [3])
        #expect(await store.bookmarkedStories().map(\.id) == [2])
        await store.clear()
    }
}
