import XCTest
@testable import ProjectJadeShared

/// Two devices (Mac and iPhone) must end up showing the same Brief and Feed, whichever saves first.
final class ICloudConvergenceTests: XCTestCase {
    /// Stand-in for the CloudKit record: the first save for a key wins unless it's an explicit overwrite.
    private final class FakeICloud {
        var briefs: [String: DailyBriefingPayload] = [:]

        /// Mirrors `AIResultsCloudStore.saveIfAbsent`: returns the server's copy when one exists already.
        func saveIfAbsent(_ payload: DailyBriefingPayload, key: String) -> DailyBriefingPayload? {
            if let existing = briefs[key] { return existing }
            briefs[key] = payload
            return nil
        }
    }

    /// One device: its local brief plus the two operations that touch iCloud.
    private struct Device {
        var local: DailyBriefingPayload?

        mutating func generate(_ ours: DailyBriefingPayload, cloud: FakeICloud, key: String) {
            let existing = cloud.saveIfAbsent(ours, key: key)
            local = BriefConvergence.winner(ours: ours, serverExisting: existing)
        }

        mutating func pull(cloud: FakeICloud, key: String, now: Date) {
            if let replacement = BriefConvergence.replacement(local: local, cloud: cloud.briefs[key], now: now) {
                local = replacement
            }
        }
    }

    private let now = Date()
    private let key = "2026-12-14"

    private func brief(_ intro: String, offset: TimeInterval) -> DailyBriefingPayload {
        DailyBriefingPayload(generatedAt: now.addingTimeInterval(offset), sinceDate: nil, introText: intro, sections: [])
    }

    func testBriefSettlesOnFirstSaveWhenMacSavesFirst() {
        let cloud = FakeICloud()
        var mac = Device(), phone = Device()
        mac.generate(brief("mac", offset: -60), cloud: cloud, key: key)
        phone.generate(brief("phone", offset: -30), cloud: cloud, key: key)
        mac.pull(cloud: cloud, key: key, now: now)
        phone.pull(cloud: cloud, key: key, now: now)
        XCTAssertEqual(mac.local?.introText, "mac")
        XCTAssertEqual(phone.local?.introText, "mac")
    }

    func testBriefSettlesOnFirstSaveWhenPhoneSavesFirst() {
        let cloud = FakeICloud()
        var mac = Device(), phone = Device()
        phone.generate(brief("phone", offset: -60), cloud: cloud, key: key)
        mac.generate(brief("mac", offset: -30), cloud: cloud, key: key)
        mac.pull(cloud: cloud, key: key, now: now)
        phone.pull(cloud: cloud, key: key, now: now)
        XCTAssertEqual(mac.local?.introText, "phone")
        XCTAssertEqual(phone.local?.introText, "phone")
    }

    /// Both ran offline (iCloud unreachable), each kept its own; once one reaches iCloud the other adopts it.
    func testDivergentLocalCopiesConvergeOnPull() {
        let cloud = FakeICloud()
        var mac = Device(local: brief("mac", offset: -60))
        var phone = Device(local: brief("phone", offset: -10))
        cloud.briefs[key] = mac.local
        phone.pull(cloud: cloud, key: key, now: now)
        mac.pull(cloud: cloud, key: key, now: now)
        XCTAssertEqual(phone.local?.introText, "mac", "iCloud wins even over a newer local run")
        XCTAssertEqual(mac.local?.introText, "mac")
    }

    func testExplicitRegenerateReplacesTheCopyEverywhere() {
        let cloud = FakeICloud()
        var mac = Device(), phone = Device()
        mac.generate(brief("first", offset: -120), cloud: cloud, key: key)
        phone.pull(cloud: cloud, key: key, now: now)
        // Regenerate on the iPhone overwrites the record.
        let regenerated = brief("regenerated", offset: -5)
        cloud.briefs[key] = regenerated
        phone.local = regenerated
        mac.pull(cloud: cloud, key: key, now: now)
        XCTAssertEqual(mac.local?.introText, "regenerated")
        XCTAssertEqual(phone.local?.introText, "regenerated")
    }

    func testPullKeepsLocalEditsToTheSameRun() {
        let shared = brief("shared", offset: -60)
        // Same run with a sender removed locally (same generatedAt): not replaced.
        let edited = DailyBriefingPayload(generatedAt: shared.generatedAt, sinceDate: nil, introText: "shared", sections: [])
        XCTAssertNil(BriefConvergence.replacement(local: edited, cloud: shared, now: now))
    }

    func testPullIgnoresYesterdaysAndFailedCloudCopies() {
        let yesterday = brief("old", offset: -2 * 86_400)
        XCTAssertNil(BriefConvergence.replacement(local: nil, cloud: yesterday, now: now))
        let failed = brief("Couldn't generate the brief", offset: -10)
        XCTAssertNil(BriefConvergence.replacement(local: nil, cloud: failed, now: now))
        XCTAssertNil(BriefConvergence.replacement(local: brief("x", offset: -1), cloud: nil, now: now))
    }

    // MARK: Feed

    private func generation(_ summary: String) -> InsightGenerationResult {
        try! JSONDecoder().decode(
            InsightGenerationResult.self,
            from: Data(#"{"summary":"\#(summary)","keyPoints":[],"themeTag":"tech","confidence":0.9}"#.utf8)
        )
    }

    private func cards(gmailId: String, emailId: Int, _ summaries: [String]) -> [InsightCard] {
        InsightEngine.cards(
            from: summaries.map(generation),
            emailId: emailId,
            gmailId: gmailId,
            accountEmail: "a@example.com",
            sender: "news@example.com",
            senderName: "News",
            subject: "Issue"
        )
    }

    func testFeedCardIdsAreTheSameOnEveryDevice() {
        let mac = cards(gmailId: "g1", emailId: 1, ["mac a", "mac b"])
        let phone = cards(gmailId: "g1", emailId: 1, ["phone a", "phone b"])
        XCTAssertEqual(mac.map(\.id), phone.map(\.id))
    }

    func testFeedRecordsFromTwoDevicesDedupeToOneSet() {
        let other = cards(gmailId: "g0", emailId: 0, ["other"])
        let phoneCopy = cards(gmailId: "g1", emailId: 1, ["phone a", "phone b"])
        let macCopy = cards(gmailId: "g1", emailId: 1, ["mac a", "mac b", "mac c"])
        let stored = other + phoneCopy

        // The Mac's copy won in iCloud: the phone swaps its cards for it, in place, with no duplicates.
        let result = FeedConvergence.replacing(emailId: 1, with: macCopy, in: stored)
        XCTAssertEqual(result, other + macCopy)
        XCTAssertEqual(Set(result!.map(\.id)).count, result!.count)

        // Already the same: nothing to do, in either direction.
        XCTAssertNil(FeedConvergence.replacing(emailId: 1, with: macCopy, in: result!))
    }

    func testFeedReplacementKeepsPositionAndAddsMissingNewsletters() {
        let a = cards(gmailId: "ga", emailId: 10, ["a"])
        let b = cards(gmailId: "gb", emailId: 11, ["b"])
        let c = cards(gmailId: "gc", emailId: 12, ["c"])
        let newB = cards(gmailId: "gb", emailId: 11, ["b2", "b3"])
        XCTAssertEqual(FeedConvergence.replacing(emailId: 11, with: newB, in: a + b + c), a + newB + c)
        XCTAssertEqual(FeedConvergence.replacing(emailId: 13, with: cards(gmailId: "gd", emailId: 13, ["d"]), in: a),
                       a + cards(gmailId: "gd", emailId: 13, ["d"]))
        XCTAssertNil(FeedConvergence.replacing(emailId: 10, with: [], in: a))
    }

    func testFeedStoreReplacesStoriesForOneEmail() async {
        let store = StoriesFeedStore(fileName: "convergence_test_\(UUID().uuidString).json",
                                     appSupportFolderName: "ProjectJadeTests")
        let phoneCopy = cards(gmailId: "g1", emailId: 1, ["phone"])
        await store.appendStories(phoneCopy)
        let macCopy = cards(gmailId: "g1", emailId: 1, ["mac"])
        let changed = await store.replaceStories(forEmailId: 1, with: macCopy)
        XCTAssertTrue(changed)
        let stored = await store.allStoredStories()
        XCTAssertEqual(stored, macCopy)
        let again = await store.replaceStories(forEmailId: 1, with: macCopy)
        XCTAssertFalse(again)
    }

    func testMarkerCarriesARevisionButReadsAsTheDay() {
        let suite = "ICloudConvergenceTests.synced"
        let synced = UserDefaults(suiteName: suite)!
        synced.removePersistentDomain(forName: suite)
        defer { synced.removePersistentDomain(forName: suite) }
        let markers = DailyAutoRunMarkers(local: UserDefaults(suiteName: suite + ".local")!, synced: synced)
        markers.markSynced(.brief, day: "2026-12-14")
        XCTAssertEqual(markers.syncedDay(.brief), "2026-12-14")
        XCTAssertTrue(synced.string(forKey: DailyAutoRunMarkers.key(.brief))?.hasPrefix("2026-12-14@") == true)
    }
}
