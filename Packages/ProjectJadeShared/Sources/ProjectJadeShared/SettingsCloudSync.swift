//
//  SettingsCloudSync.swift
//  ProjectJadeShared
//
//  Syncs settings between the user's devices through iCloud key-value storage
//  (NSUbiquitousKeyValueStore). Both apps share one store via the
//  `com.apple.developer.ubiquity-kvstore-identifier` entitlement.
//
//  Synced: Stories preferences (See More / See Less, excluded senders), Brief preferences,
//  feature toggles, prompts, model choices and per-account inclusion. Not synced: API keys
//  (keychain), notifications toggle, generated stories and briefs.
//
//  Each item is one blob stamped with when it changed; the newest one wins. Applying a
//  remote blob never pushes, and a push identical to what's already in iCloud is skipped,
//  so devices don't ping-pong.
//

import Foundation

public enum SyncedSetting: String, CaseIterable, Sendable {
    case interestProfile
    case accountInclusions
    case llmSettings
    case preferences
    case feedState
}

@MainActor
public final class SettingsCloudSync {
    public static let shared = SettingsCloudSync()

    /// UserDefaults keys synced as one `preferences` blob. Missing key = default value.
    static let syncedDefaultsKeys: [String] = [
        "settings.feature.llmEnabled",
        "settings.feature.storiesEnabled",
        "settings.feature.briefEnabled",
        "settings.feature.quickReplyEnabled",
        "settings.feature.emailSummaryEnabled",
        "plugin.prompt.brief.system",
        "plugin.prompt.brief.user",
        "plugin.prompt.stories.system",
        "plugin.prompt.stories.user",
        "plugin.prompt.quickReply.system",
        "plugin.prompt.quickReply.user",
        "brief.preferences.v1",
        "appearance.displayName",
        "appearance.paletteMode",
        "appearance.presetPaletteID",
        "appearance.customPaletteJSON",
        "catchup.account.order",
        "unsubscribe.state.v1"
    ]

    struct Blob: Codable, Equatable {
        var modifiedAt: Date
        var data: Data
    }

    private let store = NSUbiquitousKeyValueStore.default
    private let defaults = UserDefaults.standard
    /// Sync bookkeeping lives outside `.standard` so writing it doesn't fire the defaults-changed observer.
    private let bookkeeping = UserDefaults(suiteName: "ProjectJade.SettingsCloudSync") ?? .standard
    private var started = false
    private var isApplying = false
    private var isHandlingDefaultsChange = false
    private var pendingPreferencesCheck = false
    /// Last bytes pushed per item, so repeats are skipped even when iCloud isn't reachable.
    private var lastPushed: [SyncedSetting: Data] = [:]
    private var observers: [NSObjectProtocol] = []

    private init() {}

    // MARK: - Lifecycle

    /// Pulls what's in iCloud, seeds iCloud with anything only this device has, then follows changes.
    public func start() async {
        guard !started else { return }
        started = true

        observers.append(NotificationCenter.default.addObserver(
            forName: NSUbiquitousKeyValueStore.didChangeExternallyNotification,
            object: store,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                Task { await self.pullAll() }
            }
        })
        observers.append(NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification,
            object: defaults,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.preferencesMayHaveChanged()
            }
        })

        store.synchronize()
        await pullAll()
        await seedMissing()
    }

    // MARK: - Local changes

    /// Called by a store after it saved a user change.
    public func localDidChange(_ item: SyncedSetting, data: Data) {
        guard started, !isApplying else { return }
        if lastPushed[item] == data || remoteBlob(item)?.data == data {
            lastPushed[item] = data
            return
        }
        lastPushed[item] = data
        let blob = Blob(modifiedAt: Date(), data: data)
        guard let encoded = try? JSONEncoder().encode(blob) else { return }
        store.set(encoded, forKey: cloudKey(item))
        setLocalStamp(blob.modifiedAt, for: item)
        store.synchronize()
    }

    /// UserDefaults posts this for every write anywhere in the app; coalesce to one check per run-loop turn
    /// and never re-enter (reading defaults inside the handler can post again).
    private func preferencesMayHaveChanged() {
        guard started, !isApplying, !isHandlingDefaultsChange, !pendingPreferencesCheck else { return }
        pendingPreferencesCheck = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.pendingPreferencesCheck = false
            self.isHandlingDefaultsChange = true
            defer { self.isHandlingDefaultsChange = false }
            self.localDidChange(.preferences, data: Self.encodePreferences(self.currentPreferences()))
        }
    }

    // MARK: - Remote changes

    private func pullAll() async {
        for item in SyncedSetting.allCases {
            await pull(item)
        }
    }

    private func pull(_ item: SyncedSetting) async {
        guard let remote = remoteBlob(item) else { return }
        let localStamp = localStamp(for: item)
        if let localStamp, remote.modifiedAt <= localStamp { return }
        let firstJoin = localStamp == nil

        isApplying = true
        let mergedForPush = await apply(item, data: remote.data, firstJoin: firstJoin)
        isApplying = false
        setLocalStamp(remote.modifiedAt, for: item)

        // First time this device joins: anything only it had is merged in and shared back.
        if let mergedForPush, mergedForPush != remote.data {
            localDidChange(item, data: mergedForPush)
        }
    }

    /// Applies remote data locally. Returns merged data to push back, if a first-join merge added anything.
    private func apply(_ item: SyncedSetting, data: Data, firstJoin: Bool) async -> Data? {
        switch item {
        case .interestProfile:
            return await InterestProfileStore.shared.applyFromCloud(data, mergeWithLocal: firstJoin)
        case .accountInclusions:
            await AccountInclusionStore.shared.applyFromCloud(data)
            return nil
        case .llmSettings:
            await LLMSettingsStore.shared.applyFromCloud(data)
            return nil
        case .preferences:
            guard let remote = Self.decodePreferences(data) else { return nil }
            var merged = remote
            if firstJoin {
                merged = currentPreferences().merging(remote) { _, theirs in theirs }
            }
            writePreferences(merged)
            FeatureFlagsStore.shared.reloadFromDefaults()
            AppearanceSettingsStore.shared.reloadFromDefaults()
            return firstJoin ? Self.encodePreferences(merged) : nil
        case .feedState:
            // Always merged, so reads and bookmarks made on two devices at once both survive.
            return await StoriesFeedStore.shared.applySyncLog(data)
        }
    }

    /// Items iCloud doesn't have yet get this device's copy.
    private func seedMissing() async {
        for item in SyncedSetting.allCases where remoteBlob(item) == nil {
            let data: Data?
            switch item {
            case .interestProfile: data = await InterestProfileStore.shared.cloudData()
            case .accountInclusions: data = await AccountInclusionStore.shared.cloudData()
            case .llmSettings: data = await LLMSettingsStore.shared.cloudData()
            case .preferences: data = Self.encodePreferences(currentPreferences())
            case .feedState: data = await StoriesFeedStore.shared.syncLogData()
            }
            if let data { localDidChange(item, data: data) }
        }
    }

    // MARK: - Preferences blob

    enum PreferenceValue: Codable, Equatable {
        case bool(Bool)
        case string(String)
        case data(Data)
        case strings([String])
    }

    private func currentPreferences() -> [String: PreferenceValue] {
        var values: [String: PreferenceValue] = [:]
        for key in Self.syncedDefaultsKeys {
            switch defaults.object(forKey: key) {
            case let value as Data: values[key] = .data(value)
            case let value as [String]: values[key] = .strings(value)
            case let value as String: values[key] = .string(value)
            case let value as Bool: values[key] = .bool(value)
            default: break
            }
        }
        return values
    }

    private func writePreferences(_ values: [String: PreferenceValue]) {
        for key in Self.syncedDefaultsKeys {
            switch values[key] {
            case .bool(let value): defaults.set(value, forKey: key)
            case .string(let value): defaults.set(value, forKey: key)
            case .data(let value): defaults.set(value, forKey: key)
            case .strings(let value): defaults.set(value, forKey: key)
            case nil: defaults.removeObject(forKey: key)
            }
        }
    }

    static func encodePreferences(_ values: [String: PreferenceValue]) -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return (try? encoder.encode(values)) ?? Data()
    }

    static func decodePreferences(_ data: Data) -> [String: PreferenceValue]? {
        try? JSONDecoder().decode([String: PreferenceValue].self, from: data)
    }

    // MARK: - Storage helpers

    private func cloudKey(_ item: SyncedSetting) -> String { "sync.v1.\(item.rawValue)" }
    private func stampKey(_ item: SyncedSetting) -> String { "sync.v1.localStamp.\(item.rawValue)" }

    private func remoteBlob(_ item: SyncedSetting) -> Blob? {
        guard let data = store.data(forKey: cloudKey(item)) else { return nil }
        return try? JSONDecoder().decode(Blob.self, from: data)
    }

    private func localStamp(for item: SyncedSetting) -> Date? {
        bookkeeping.object(forKey: stampKey(item)) as? Date
    }

    private func setLocalStamp(_ date: Date, for item: SyncedSetting) {
        bookkeeping.set(date, forKey: stampKey(item))
    }

    /// Deterministic JSON so identical settings produce identical bytes.
    public nonisolated static func stableEncode<T: Encodable>(_ value: T) -> Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return try? encoder.encode(value)
    }
}
