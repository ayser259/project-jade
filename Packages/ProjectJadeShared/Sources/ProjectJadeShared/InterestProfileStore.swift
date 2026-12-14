import Foundation

public actor InterestProfileStore {
    public static let shared = InterestProfileStore()

    private let fileName = "interest_profile.json"
    private var profile = InterestProfile.empty
    private var didLoad = false
    private let minScore = -1.0
    private let maxScore = 1.0

    public func currentProfile() async -> InterestProfile {
        await ensureLoaded()
        return profile
    }

    public func applySignal(_ signal: InterestSignal) async {
        await ensureLoaded()
        let delta = signal.signalType == .more ? 0.2 : -0.2
        let normalizedTheme = signal.themeTag.lowercased()
        let normalizedSender = signal.sender.lowercased()

        profile.themeScores[normalizedTheme] = clamped((profile.themeScores[normalizedTheme] ?? 0) + delta)
        profile.senderScores[normalizedSender] = clamped((profile.senderScores[normalizedSender] ?? 0) + delta)

        profile.recentSignals.append(signal)
        profile.recentSignals = Array(profile.recentSignals.suffix(200))
        profile.updatedAt = Date()
        await persist()
    }

    public func shouldProcessNewsletter(themeTag: String, sender: String) async -> Bool {
        await ensureLoaded()
        if isExcludedLoaded(sender) { return false }
        let themeScore = profile.themeScores[themeTag.lowercased()] ?? 0
        let senderScore = profile.senderScores[sender.lowercased()] ?? 0
        return (themeScore + senderScore) > -0.8
    }

    // MARK: - Editing preferences from Settings

    /// Same nudge as a See More / See Less tap, for one topic.
    public func adjustTheme(_ theme: String, more: Bool) async {
        await ensureLoaded()
        let key = theme.lowercased()
        profile.themeScores[key] = clamped((profile.themeScores[key] ?? 0) + (more ? 0.2 : -0.2))
        profile.updatedAt = Date()
        await persist()
    }

    /// Same nudge as a See More / See Less tap, for one sender.
    public func adjustSender(_ sender: String, more: Bool) async {
        await ensureLoaded()
        let key = sender.lowercased()
        profile.senderScores[key] = clamped((profile.senderScores[key] ?? 0) + (more ? 0.2 : -0.2))
        profile.updatedAt = Date()
        await persist()
    }

    public func forgetTheme(_ theme: String) async {
        await ensureLoaded()
        profile.themeScores.removeValue(forKey: theme.lowercased())
        await persist()
    }

    public func forgetSender(_ sender: String) async {
        await ensureLoaded()
        profile.senderScores.removeValue(forKey: sender.lowercased())
        await persist()
    }

    /// Clears See More / See Less history. Excluded senders are kept.
    public func resetPreferences() async {
        await ensureLoaded()
        profile.themeScores = [:]
        profile.senderScores = [:]
        profile.recentSignals = []
        profile.updatedAt = Date()
        await persist()
    }

    // MARK: - Excluded senders

    /// Stop generating stories from this sender.
    public func excludeSender(_ sender: String) async {
        await ensureLoaded()
        let key = Self.senderKey(sender)
        guard !key.isEmpty, !profile.excludedSenders.contains(key) else { return }
        profile.excludedSenders.append(key)
        profile.updatedAt = Date()
        await persist()
    }

    /// Allow stories from this sender again.
    public func includeSender(_ sender: String) async {
        await ensureLoaded()
        let key = Self.senderKey(sender)
        profile.excludedSenders.removeAll { $0 == key }
        profile.updatedAt = Date()
        await persist()
    }

    public func excludedSenders() async -> [String] {
        await ensureLoaded()
        return profile.excludedSenders.sorted()
    }

    public func isSenderExcluded(_ sender: String) async -> Bool {
        await ensureLoaded()
        return isExcludedLoaded(sender)
    }

    private func isExcludedLoaded(_ sender: String) -> Bool {
        let key = Self.senderKey(sender)
        return !key.isEmpty && profile.excludedSenders.contains(key)
    }

    /// Bare lowercased address from "Name <a@b.com>" or "a@b.com".
    static func senderKey(_ sender: String) -> String {
        let trimmed = sender.trimmingCharacters(in: .whitespacesAndNewlines)
        if let open = trimmed.lastIndex(of: "<"), let close = trimmed.lastIndex(of: ">"), open < close {
            return String(trimmed[trimmed.index(after: open)..<close])
                .trimmingCharacters(in: .whitespaces)
                .lowercased()
        }
        return trimmed.lowercased()
    }

    private func clamped(_ value: Double) -> Double {
        min(max(value, minScore), maxScore)
    }

    /// Call after an external process replaces `interest_profile.json` on disk (e.g. future sync).
    public func invalidateAfterExternalFileChange() {
        didLoad = false
    }

    /// Removes persisted interest profile (e.g. full sign-out).
    public func clear() async {
        let url = appSupportURL().appendingPathComponent(fileName)
        try? FileManager.default.removeItem(at: url)
        profile = .empty
        didLoad = false
    }

    private func ensureLoaded() async {
        guard !didLoad else { return }
        didLoad = true
        profile = await loadFromDisk() ?? .empty
    }

    private func loadFromDisk() async -> InterestProfile? {
        let fileURL = appSupportURL().appendingPathComponent(fileName)
        guard let data = try? Data(contentsOf: fileURL) else {
            return nil
        }
        return try? JSONDecoder().decode(InterestProfile.self, from: data)
    }

    private func persist(syncToCloud: Bool = true) async {
        let fileURL = appSupportURL().appendingPathComponent(fileName)
        do {
            let data = try JSONEncoder().encode(profile)
            try data.write(to: fileURL, options: .atomic)
        } catch {
            logError("Failed to persist interest profile: \(error)", category: "Settings")
        }
        if syncToCloud, let data = SettingsCloudSync.stableEncode(profile) {
            await SettingsCloudSync.shared.localDidChange(.interestProfile, data: data)
        }
    }

    // MARK: - iCloud sync

    func cloudData() async -> Data? {
        await ensureLoaded()
        return SettingsCloudSync.stableEncode(profile)
    }

    /// Takes the profile from iCloud. On a device's first sync, keeps its own ratings and exclusions too
    /// and returns the merged profile to share back.
    func applyFromCloud(_ data: Data, mergeWithLocal: Bool) async -> Data? {
        guard let remote = try? JSONDecoder().decode(InterestProfile.self, from: data) else { return nil }
        await ensureLoaded()
        var next = remote
        if mergeWithLocal {
            next.themeScores = profile.themeScores.merging(remote.themeScores) { _, theirs in theirs }
            next.senderScores = profile.senderScores.merging(remote.senderScores) { _, theirs in theirs }
            next.excludedSenders = Array(Set(profile.excludedSenders).union(remote.excludedSenders)).sorted()
        }
        profile = next
        await persist(syncToCloud: false)
        return mergeWithLocal ? SettingsCloudSync.stableEncode(next) : nil
    }

    private func appSupportURL() -> URL {
        let fm = FileManager.default
        let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fm.urls(for: .documentDirectory, in: .userDomainMask).first!
        let dir = base.appendingPathComponent("ProjectJade", isDirectory: true)
        if !fm.fileExists(atPath: dir.path) {
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }
}
