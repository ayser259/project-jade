import Foundation

/// App entry points for cross-device sync. Settings and preferences sync through iCloud
/// key-value storage (`SettingsCloudSync`); API keys through iCloud Keychain (`SyncedKeychain`).
public enum AppLifecycleCloudSync {
    /// On launch: start observing iCloud changes, pull and merge, and seed anything missing.
    public static func performStartupSync() async {
        await SettingsCloudSync.shared.start()
        await MainActor.run { DailyAutoGenerator.shared.start() }
    }

    /// When the app goes to the background: hand pending changes to iCloud now.
    public static func pushLocalStateOnly() async {
        await MainActor.run { _ = NSUbiquitousKeyValueStore.default.synchronize() }
    }
}
