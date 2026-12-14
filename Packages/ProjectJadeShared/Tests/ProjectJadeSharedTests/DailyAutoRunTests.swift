import XCTest
@testable import ProjectJadeShared

/// Once-a-day Brief/Feed run: the gate decision plus the local and iCloud day markers.
final class DailyAutoRunTests: XCTestCase {
    private var local: UserDefaults!
    private var synced: UserDefaults!
    private var markers: DailyAutoRunMarkers!
    private let calendar: Calendar = {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "America/Toronto")!
        return cal
    }()

    override func setUp() {
        super.setUp()
        local = UserDefaults(suiteName: "DailyAutoRunTests.local")!
        synced = UserDefaults(suiteName: "DailyAutoRunTests.synced")!
        local.removePersistentDomain(forName: "DailyAutoRunTests.local")
        synced.removePersistentDomain(forName: "DailyAutoRunTests.synced")
        markers = DailyAutoRunMarkers(local: local, synced: synced)
    }

    override func tearDown() {
        local.removePersistentDomain(forName: "DailyAutoRunTests.local")
        synced.removePersistentDomain(forName: "DailyAutoRunTests.synced")
        super.tearDown()
    }

    private func date(_ day: Int, hour: Int) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour))!
    }

    /// One refresh: decides, and marks the local day the way DailyAutoGenerator does when it runs.
    private func refresh(
        _ feature: DailyAutoRunFeature = .brief,
        at now: Date,
        enabled: Bool = true,
        available: Bool = true,
        hasLocalResult: Bool = false
    ) -> DailyAutoRunDecision {
        let today = DailyAutoRunGate.dayKey(now, calendar: calendar)
        let decision = DailyAutoRunGate.decide(
            enabled: enabled,
            available: available,
            today: today,
            localDay: markers.localDay(feature),
            syncedDay: markers.syncedDay(feature),
            hasLocalResultForToday: hasLocalResult
        )
        if decision == .generate || decision == .useSynced {
            markers.markLocal(feature, day: today)
        }
        return decision
    }

    func testDayKeyUsesLocalCalendarDay() {
        XCTAssertEqual(DailyAutoRunGate.dayKey(date(14, hour: 0), calendar: calendar), "2026-12-14")
        XCTAssertEqual(DailyAutoRunGate.dayKey(date(14, hour: 23), calendar: calendar), "2026-12-14")
    }

    func testFirstRefreshOfTheDayGenerates() {
        XCTAssertEqual(refresh(at: date(14, hour: 8)), .generate)
    }

    func testSecondRefreshSameDayDoesNotGenerate() {
        XCTAssertEqual(refresh(at: date(14, hour: 8)), .generate)
        XCTAssertEqual(refresh(at: date(14, hour: 13)), .alreadyRanToday)
        XCTAssertEqual(refresh(at: date(14, hour: 23)), .alreadyRanToday)
    }

    func testNextDayGeneratesAgain() {
        XCTAssertEqual(refresh(at: date(14, hour: 8)), .generate)
        XCTAssertEqual(refresh(at: date(15, hour: 7)), .generate)
    }

    func testFeaturesAreGatedSeparately() {
        XCTAssertEqual(refresh(.brief, at: date(14, hour: 8)), .generate)
        XCTAssertEqual(refresh(.stories, at: date(14, hour: 9)), .generate)
        XCTAssertEqual(refresh(.stories, at: date(14, hour: 10)), .alreadyRanToday)
    }

    func testDisabledFeatureIsSkippedAndStillRunsLaterWhenTurnedOn() {
        XCTAssertEqual(refresh(at: date(14, hour: 8), enabled: false), .disabled)
        XCTAssertNil(markers.localDay(.brief))
        XCTAssertEqual(refresh(at: date(14, hour: 9)), .generate)
    }

    func testUnavailableModelIsSkipped() {
        XCTAssertEqual(refresh(.stories, at: date(14, hour: 8), available: false), .unavailable)
        XCTAssertNil(markers.localDay(.stories))
    }

    func testTodaysResultAlreadyHereSkipsGeneration() {
        XCTAssertEqual(refresh(at: date(14, hour: 8), hasLocalResult: true), .alreadyRanToday)
    }

    // MARK: iCloud handoff

    func testResultSyncedFromAnotherDeviceTodayIsUsedInsteadOfGenerating() {
        markers.markSynced(.brief, day: "2026-12-14")
        XCTAssertEqual(refresh(at: date(14, hour: 9)), .useSynced)
        // Using it counts as this device's run for the day.
        XCTAssertEqual(refresh(at: date(14, hour: 12)), .alreadyRanToday)
    }

    func testStaleSyncedResultFromYesterdayDoesNotSkipGeneration() {
        markers.markSynced(.stories, day: "2026-12-13")
        XCTAssertEqual(refresh(.stories, at: date(14, hour: 9)), .generate)
    }

    func testWithoutICloudOnlyTheLocalMarkerIsUsed() {
        let localOnly = DailyAutoRunMarkers(local: local, synced: nil)
        localOnly.markSynced(.brief, day: "2026-12-14")
        XCTAssertNil(localOnly.syncedDay(.brief))
        let decision = DailyAutoRunGate.decide(
            enabled: true,
            available: true,
            today: "2026-12-14",
            localDay: localOnly.localDay(.brief),
            syncedDay: localOnly.syncedDay(.brief),
            hasLocalResultForToday: false
        )
        XCTAssertEqual(decision, .generate)
    }

    func testBriefUsableOnlyOnItsOwnDayAndNotWhenFailed() {
        let today = date(14, hour: 9)
        let good = DailyBriefingPayload(generatedAt: date(14, hour: 7), sinceDate: nil, introText: "Morning.", sections: [])
        let yesterday = DailyBriefingPayload(generatedAt: date(13, hour: 22), sinceDate: nil, introText: "Evening.", sections: [])
        let failed = DailyBriefingPayload(generatedAt: date(14, hour: 7), sinceDate: nil, introText: "Couldn't generate a brief.", sections: [])
        XCTAssertTrue(DailyBriefGeneration.isUsable(good, on: today, calendar: calendar))
        XCTAssertFalse(DailyBriefGeneration.isUsable(yesterday, on: today, calendar: calendar))
        XCTAssertFalse(DailyBriefGeneration.isUsable(failed, on: today, calendar: calendar))
        XCTAssertFalse(DailyBriefGeneration.isUsable(nil, on: today, calendar: calendar))
    }
}
