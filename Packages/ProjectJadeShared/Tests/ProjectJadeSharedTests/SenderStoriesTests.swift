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
