//
//  SenderStories.swift
//  ProjectJadeShared
//
//  Stories are shown one card per sender: an overview of everything that sender sent,
//  plus one topic row per story that opens the source email.
//

import Foundation

public struct SenderStoryGroup: Identifiable, Hashable, Sendable {
    /// Lowercased sender address.
    public let id: String
    public let displayName: String
    /// Newest first.
    public let stories: [InsightCard]

    public var emailCount: Int { Set(stories.map(\.emailId)).count }

    /// Groups stories by sender, ordered by each sender's newest story. `stories` is oldest first (append order).
    public static func groups(from stories: [InsightCard]) -> [SenderStoryGroup] {
        var order: [String] = []
        var bySender: [String: [InsightCard]] = [:]
        for story in stories.reversed() {
            let key = InterestProfileStore.senderKey(story.sender)
            if bySender[key] == nil { order.append(key) }
            bySender[key, default: []].append(story)
        }
        return order.compactMap { key in
            guard let items = bySender[key], let first = items.first else { return nil }
            let name = items.compactMap(\.senderName).first { !$0.isEmpty } ?? first.sender
            return SenderStoryGroup(id: key, displayName: name, stories: items)
        }
    }

    /// Changes whenever the set of stories in the group changes, so cached digests go stale.
    var digestKey: String {
        "\(id)|" + stories.map { String($0.id) }.sorted().joined(separator: ",")
    }
}

/// Short overview of everything one sender covered. Generated on device only (free), cached by content.
public actor SenderDigestStore {
    public static let shared = SenderDigestStore()

    private let defaultsKey = "stories.senderDigests.v1"
    private var cache: [String: String] = [:]
    private var didLoad = false
    private var inFlight: [String: Task<String?, Never>] = [:]

    /// Cached or freshly generated overview, or nil when there is one story (its summary is enough)
    /// or Apple Intelligence isn't available.
    public func digest(for group: SenderStoryGroup) async -> String? {
        guard group.stories.count > 1 else { return nil }
        load()
        if let cached = cache[group.digestKey] { return cached }
        guard OnDeviceLanguageModel.isAvailable else { return nil }
        let key = group.digestKey
        // Generation runs in its own task: the Stories screen reloading must not cancel it, and
        // repeat requests for the same sender share one run.
        let task: Task<String?, Never>
        if let running = inFlight[key] {
            task = running
        } else {
            let topics = group.stories.map { story in
                "- \(story.subject): \(story.summary)"
            }
            let sender = group.displayName
            task = Task.detached(priority: .utility) {
                if let shared = await AIResultsCloudStore.shared.fetch(String.self, kind: .senderDigest, key: key) {
                    return shared
                }
                let made = await OnDeviceLanguageModel.senderDigest(sender: sender, topics: topics)
                if let made {
                    await AIResultsCloudStore.shared.save(made, kind: .senderDigest, key: key)
                }
                return made
            }
            inFlight[key] = task
        }
        let result = await task.value
        inFlight[key] = nil
        guard let digest = result else {
            return nil
        }
        cache[group.digestKey] = digest
        prune(keeping: group)
        persist()
        return digest
    }

    private func load() {
        guard !didLoad else { return }
        didLoad = true
        if let data = UserDefaults.standard.data(forKey: defaultsKey),
           let decoded = try? JSONDecoder().decode([String: String].self, from: data) {
            cache = decoded
        }
    }

    /// Keep only the newest digest per sender so the cache doesn't grow forever.
    private func prune(keeping group: SenderStoryGroup) {
        let prefix = "\(group.id)|"
        for key in cache.keys where key.hasPrefix(prefix) && key != group.digestKey {
            cache.removeValue(forKey: key)
        }
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(cache) {
            UserDefaults.standard.set(data, forKey: defaultsKey)
        }
    }
}
