//
//  DailyAutoGeneration.swift
//  ProjectJadeShared
//
//  Makes the Daily Brief and the Feed once a day, after the first successful inbox refresh
//  of the day, and hands them to the user's other Apple devices through iCloud:
//
//  - The results themselves travel through `AIResultsCloudStore` (CloudKit, private database):
//    the brief as one record per day, Feed cards as one record per newsletter.
//  - A small "generated for day X" marker per feature travels through iCloud key-value storage,
//    so whichever device runs first does the work and the others pick its results up instead
//    of generating (and paying) again. A marker arriving from another device also pulls the
//    results here straight away, so the Dashboard, Brief and Feed update in place.
//  - Without iCloud (signed out, or no entitlement in a debug build) only the local marker is used.
//
//  Cost: each run is the same single batch a manual refresh does (one brief; one Feed batch of
//  at most 12 newsletters), never a per-email run on every refresh.
//

import Foundation

public extension Notification.Name {
    /// Posted after Feed stories were generated or pulled from another device.
    static let feedStoriesDidUpdate = Notification.Name("FeedStoriesDidUpdate")
}

// MARK: - Gate

public enum DailyAutoRunFeature: String, CaseIterable, Sendable {
    case brief
    case stories

    var refreshable: RefreshableFeature {
        switch self {
        case .brief: return .brief
        case .stories: return .stories
        }
    }
}

public enum DailyAutoRunDecision: Equatable, Sendable {
    /// Nothing for today yet: generate.
    case generate
    /// Another device already made today's result: pull it from iCloud instead of generating.
    case useSynced
    /// This device already ran (or already has today's result).
    case alreadyRanToday
    /// Feature switched off.
    case disabled
    /// No model available (no API key, or on-device AI unavailable).
    case unavailable
}

/// The once-a-day rule, free of side effects so it can be tested.
public enum DailyAutoRunGate {
    public static func decide(
        enabled: Bool,
        available: Bool,
        today: String,
        localDay: String?,
        syncedDay: String?,
        hasLocalResultForToday: Bool
    ) -> DailyAutoRunDecision {
        guard enabled else { return .disabled }
        guard available else { return .unavailable }
        if localDay == today || hasLocalResultForToday { return .alreadyRanToday }
        if syncedDay == today { return .useSynced }
        return .generate
    }

    /// Local calendar day, e.g. "2026-12-14".
    public static func dayKey(_ date: Date, calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }
}

// MARK: - Marker storage

/// String storage for day markers. `UserDefaults` (local) and `NSUbiquitousKeyValueStore` (iCloud) both fit.
public protocol DailyAutoRunKeyValueStore: AnyObject {
    func string(forKey key: String) -> String?
    func set(_ value: Any?, forKey key: String)
}

extension UserDefaults: DailyAutoRunKeyValueStore {}
extension NSUbiquitousKeyValueStore: DailyAutoRunKeyValueStore {}

public final class DailyAutoRunMarkers: @unchecked Sendable {
    static let keyPrefix = "dailyAutoRun.day."

    private let local: DailyAutoRunKeyValueStore
    private let synced: DailyAutoRunKeyValueStore?

    public init(local: DailyAutoRunKeyValueStore, synced: DailyAutoRunKeyValueStore?) {
        self.local = local
        self.synced = synced
    }

    public static func key(_ feature: DailyAutoRunFeature) -> String {
        keyPrefix + feature.rawValue
    }

    public func localDay(_ feature: DailyAutoRunFeature) -> String? {
        local.string(forKey: Self.key(feature))
    }

    /// The day part of the iCloud marker ("2026-12-14@1765700000" → "2026-12-14").
    public func syncedDay(_ feature: DailyAutoRunFeature) -> String? {
        guard let value = synced?.string(forKey: Self.key(feature)) else { return nil }
        return value.split(separator: "@", maxSplits: 1).first.map(String.init)
    }

    public func markLocal(_ feature: DailyAutoRunFeature, day: String) {
        local.set(day, forKey: Self.key(feature))
    }

    /// Tells the other devices today's result exists. Call only after it was saved to iCloud.
    public func markSynced(_ feature: DailyAutoRunFeature, day: String) {
        guard let synced else { return }
        // The timestamp makes each save a change, so other devices are told even on a second save that day.
        synced.set("\(day)@\(Int(Date().timeIntervalSince1970))", forKey: Self.key(feature))
        (synced as? NSUbiquitousKeyValueStore)?.synchronize()
    }
}

// MARK: - Brief generation (shared by manual refresh and the daily run)

public enum DailyBriefGeneration {
    /// True when the brief is today's and not a failed run's placeholder.
    public static func isUsable(_ payload: DailyBriefingPayload?, on date: Date = Date(), calendar: Calendar = .current) -> Bool {
        guard let payload else { return false }
        return calendar.isDate(payload.generatedAt, inSameDayAs: date)
            && !payload.introText.hasPrefix("Couldn't generate")
    }

    public static func persistedPayload() -> DailyBriefingPayload? {
        guard let data = UserDefaults.standard.data(forKey: DailyBriefingDefaults.persistedPayloadKey) else { return nil }
        return try? JSONDecoder().decode(DailyBriefingPayload.self, from: data)
    }

    /// Saves the brief on this device and tells every screen to reload it.
    @MainActor
    public static func persistLocal(_ payload: DailyBriefingPayload) {
        if let data = try? JSONEncoder().encode(payload) {
            UserDefaults.standard.set(data, forKey: DailyBriefingDefaults.persistedPayloadKey)
        }
        UserDefaults.standard.set(Date(), forKey: DailyBriefingDefaults.lastCheckDateKey)
        NotificationCenter.default.post(name: .briefingPayloadDidPersist, object: nil)
    }

    /// Generates the brief (the engine shares one run between callers and saves it to iCloud),
    /// saves it locally and drives the shared progress state.
    /// `explicit` (the user tapped Regenerate) replaces today's copy on every device; otherwise a
    /// brief another device saved first is adopted instead, so all devices show the same one.
    @MainActor
    @discardableResult
    public static func generate(from allEmails: [EmailListItem], explicit: Bool = false) async -> DailyBriefingPayload {
        let center = FeatureRefreshCenter.shared
        center.began(.brief)
        let built = await DailyBriefingEngine.shared.buildPayload(from: allEmails, sinceDate: nil, overwrite: explicit)
        persistLocal(built)
        center.finished(.brief, at: built.generatedAt)
        if isUsable(built) {
            DailyAutoGenerator.shared.notifyOtherDevices(.brief)
        }
        return built
    }

    /// Pulls today's brief from another device if it is newer than the one here. Returns true if one was applied.
    /// iCloud's copy wins over a different local run, so every device settles on the same brief.
    @MainActor
    @discardableResult
    public static func pullSharedForToday() async -> Bool {
        guard let shared = await DailyBriefingEngine.shared.sharedPayloadForToday() else { return false }
        if let replacement = BriefConvergence.replacement(local: persistedPayload(), cloud: shared) {
            persistLocal(replacement)
            FeatureRefreshCenter.shared.recordIfNewer(.brief, at: replacement.generatedAt)
        }
        return true
    }
}

// MARK: - Feed generation (shared by the Feed screen and the daily run)

public actor FeedStoriesGeneration {
    public static let shared = FeedStoriesGeneration()

    private var inFlight: Task<StoryGenerationBatch?, Never>?

    /// Runs one Feed batch, the same one a manual Feed refresh runs. Concurrent callers share it,
    /// and it isn't cancelled if the screen that asked goes away. Returns nil if there was nothing to do.
    /// `cloudOnly` only collects cards another device already made, without running a model.
    public func run(emails: [EmailListItem], cloudOnly: Bool = false) async -> StoryGenerationBatch? {
        if let inFlight {
            return await inFlight.value
        }
        let task = Task { await Self.perform(emails: emails, cloudOnly: cloudOnly) }
        inFlight = task
        let result = await task.value
        inFlight = nil
        return result
    }

    private static func perform(emails: [EmailListItem], cloudOnly: Bool) async -> StoryGenerationBatch? {
        let promptStates = await StoriesFeedStore.shared.promptStates()
        let candidates = await InsightEngine.shared.selectUnpromptedCandidates(from: emails, promptStates: promptStates)
        guard !candidates.isEmpty else { return nil }

        await MainActor.run { FeatureRefreshCenter.shared.began(.stories) }
        let batch = await InsightEngine.shared.generateBatch(from: candidates, cloudOnly: cloudOnly)
        for outcome in batch.outcomes {
            await StoriesFeedStore.shared.applyPromptOutcome(outcome)
        }
        if !batch.cards.isEmpty {
            await StoriesFeedStore.shared.appendStories(batch.cards)
            await StoriesFeedStore.shared.setLastGeneratedAt(Date())
        }
        let madeCards = !cloudOnly && !batch.cards.isEmpty
        await MainActor.run {
            FeatureRefreshCenter.shared.finished(.stories)
            NotificationCenter.default.post(name: .feedStoriesDidUpdate, object: nil)
            if madeCards { DailyAutoGenerator.shared.notifyOtherDevices(.stories) }
        }
        return batch
    }

    /// Replaces this device's cards with iCloud's copy for recent newsletters where they differ,
    /// so both devices show the same card text. Runs no model. Returns how many newsletters changed.
    @discardableResult
    public func reconcileWithICloud(recentEmails limit: Int = 30) async -> Int {
        let stored = await StoriesFeedStore.shared.allStoredStories()
        var seen = Set<Int>()
        var recent: [InsightCard] = []
        for story in stored.reversed() where seen.insert(story.emailId).inserted {
            recent.append(story)
            if recent.count >= limit { break }
        }
        guard !recent.isEmpty else { return 0 }

        let cloud: [(Int, [InsightCard])] = await withTaskGroup(of: (Int, [InsightCard])?.self) { group in
            var next = 0
            var collected: [(Int, [InsightCard])] = []
            func enqueue() {
                guard next < recent.count else { return }
                let story = recent[next]
                next += 1
                group.addTask {
                    guard let generations = await AIResultsCloudStore.shared.fetch(
                        [InsightGenerationResult].self, kind: .feedStories, key: story.gmailId, fresh: true
                    ), !generations.isEmpty else { return nil }
                    return (story.emailId, InsightEngine.cards(from: generations, like: story))
                }
            }
            for _ in 0..<4 { enqueue() }
            while let result = await group.next() {
                if let result { collected.append(result) }
                enqueue()
            }
            return collected
        }

        var changed = 0
        for (emailId, cards) in cloud where await StoriesFeedStore.shared.replaceStories(forEmailId: emailId, with: cards) {
            changed += 1
        }
        if changed > 0 {
            await MainActor.run { NotificationCenter.default.post(name: .feedStoriesDidUpdate, object: nil) }
        }
        return changed
    }
}

// MARK: - Daily runner

@MainActor
public final class DailyAutoGenerator {
    public static let shared = DailyAutoGenerator()

    private let markers: DailyAutoRunMarkers
    private let syncedStore: NSUbiquitousKeyValueStore?
    private var running: Set<DailyAutoRunFeature> = []
    private var latestEmails: [EmailListItem] = []
    private var observer: NSObjectProtocol?

    private init() {
        let synced: NSUbiquitousKeyValueStore? = Self.iCloudUsable ? .default : nil
        syncedStore = synced
        markers = DailyAutoRunMarkers(local: UserDefaults.standard, synced: synced)
    }

    /// No iCloud account, or running under tests: local marker only.
    private static var iCloudUsable: Bool {
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil { return false }
        if NSClassFromString("XCTestCase") != nil { return false }
        return FileManager.default.ubiquityIdentityToken != nil
    }

    /// Follows markers from the user's other devices so their results show up here right away.
    public func start() {
        guard observer == nil, let syncedStore else { return }
        observer = NotificationCenter.default.addObserver(
            forName: NSUbiquitousKeyValueStore.didChangeExternallyNotification,
            object: syncedStore,
            queue: .main
        ) { [weak self] note in
            let changed = (note.userInfo?[NSUbiquitousKeyValueStoreChangedKeysKey] as? [String]) ?? []
            MainActor.assumeIsolated {
                self?.syncedMarkersChanged(changed)
            }
        }
    }

    /// Call after a successful inbox sync. Runs each feature at most once per local day.
    public func inboxDidRefresh(allEmails: [EmailListItem]) {
        latestEmails = allEmails
        Task { await runIfDue(.brief, emails: allEmails) }
        Task { await runIfDue(.stories, emails: allEmails) }
    }

    private func runIfDue(_ feature: DailyAutoRunFeature, emails: [EmailListItem]) async {
        guard !running.contains(feature) else { return }
        let now = Date()
        let today = DailyAutoRunGate.dayKey(now)
        let flags = FeatureFlagsStore.shared

        // Every refresh first takes what the other devices made (no model runs), so all devices agree
        // even when this one already ran today.
        await pullFromICloud(feature, emails: emails)

        let enabled: Bool
        let available: Bool
        let hasLocalResult: Bool
        switch feature {
        case .brief:
            enabled = flags.showsBrief
            available = await LLMProviderRouter.shared.briefGenerationCapability().allowsGeneration
            hasLocalResult = DailyBriefGeneration.isUsable(DailyBriefGeneration.persistedPayload(), on: now)
        case .stories:
            enabled = flags.showsStories
            available = await LLMProviderRouter.shared.storiesGenerationCapability().allowsGeneration
            hasLocalResult = false
        }

        let decision = DailyAutoRunGate.decide(
            enabled: enabled,
            available: available,
            today: today,
            localDay: markers.localDay(feature),
            syncedDay: markers.syncedDay(feature),
            hasLocalResultForToday: hasLocalResult
        )
        guard decision == .generate || decision == .useSynced else {
            if decision == .alreadyRanToday { markers.markLocal(feature, day: today) }
            return
        }

        running.insert(feature)
        defer { running.remove(feature) }
        // Mark before the work so another refresh today doesn't start a second run.
        markers.markLocal(feature, day: today)
        logInfo("Daily \(feature.rawValue): \(decision == .useSynced ? "using another device's result" : "generating")", category: "DailyAutoRun")

        switch feature {
        case .brief:
            // Whether or not a marker said so, reuse a brief another device already made today.
            if await DailyBriefGeneration.pullSharedForToday() { return }
            await DailyBriefGeneration.generate(from: emails)
        case .stories:
            // The batch reuses cards other devices made for each newsletter; with a marker from
            // another device it runs no model at all.
            _ = await FeedStoriesGeneration.shared.run(emails: emails, cloudOnly: decision == .useSynced)
        }
    }

    /// Tells the user's other devices that a new brief or new Feed cards are in iCloud.
    public func notifyOtherDevices(_ feature: DailyAutoRunFeature) {
        markers.markSynced(feature, day: DailyAutoRunGate.dayKey(Date()))
    }

    /// Fetches today's brief and the Feed cards other devices made, without generating anything.
    public func syncFromICloud(allEmails: [EmailListItem]) async {
        await pullFromICloud(.brief, emails: allEmails)
        await pullFromICloud(.stories, emails: allEmails)
    }

    private func pullFromICloud(_ feature: DailyAutoRunFeature, emails: [EmailListItem]) async {
        switch feature {
        case .brief:
            guard FeatureFlagsStore.shared.showsBrief else { return }
            await DailyBriefGeneration.pullSharedForToday()
        case .stories:
            guard FeatureFlagsStore.shared.showsStories else { return }
            await FeedStoriesGeneration.shared.reconcileWithICloud()
            if !emails.isEmpty {
                _ = await FeedStoriesGeneration.shared.run(emails: emails, cloudOnly: true)
            }
        }
    }

    private func syncedMarkersChanged(_ keys: [String]) {
        let today = DailyAutoRunGate.dayKey(Date())
        if keys.contains(DailyAutoRunMarkers.key(.brief)), markers.syncedDay(.brief) == today {
            Task { await DailyBriefGeneration.pullSharedForToday() }
        }
        if keys.contains(DailyAutoRunMarkers.key(.stories)), markers.syncedDay(.stories) == today {
            let known = latestEmails
            Task {
                var emails = known
                if emails.isEmpty {
                    emails = await DashboardDataManager.shared.loadCachedSnapshot()?.allEmails ?? []
                }
                await self.pullFromICloud(.stories, emails: emails)
            }
        }
    }
}
