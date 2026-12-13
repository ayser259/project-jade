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
