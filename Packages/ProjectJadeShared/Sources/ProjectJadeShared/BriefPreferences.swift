//
//  BriefPreferences.swift
//  ProjectJadeShared
//
//  User levers for the daily brief: which sections it covers and which senders it ignores.
//

import Foundation

public enum BriefItemFeedback: Sendable {
    case more
    case less
    case excludeSender
}

public struct BriefPreferences: Codable, Equatable, Sendable {
    public var disabledSections: Set<BriefingSectionKind> = []
    /// Lowercased sender addresses the brief never includes.
    public var excludedSenders: [String] = []
    /// More / Less feedback per sender (lowercased address). Positive ranks higher; -2 or lower is left out.
    public var senderScores: [String: Int] = [:]

    public init(disabledSections: Set<BriefingSectionKind> = [], excludedSenders: [String] = [], senderScores: [String: Int] = [:]) {
        self.disabledSections = disabledSections
        self.excludedSenders = excludedSenders
        self.senderScores = senderScores
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        disabledSections = try container.decodeIfPresent(Set<BriefingSectionKind>.self, forKey: .disabledSections) ?? []
        excludedSenders = try container.decodeIfPresent([String].self, forKey: .excludedSenders) ?? []
        senderScores = try container.decodeIfPresent([String: Int].self, forKey: .senderScores) ?? [:]
    }

    private enum CodingKeys: String, CodingKey {
        case disabledSections, excludedSenders, senderScores
    }

    public func score(for sender: String) -> Int {
        senderScores[InterestProfileStore.senderKey(sender)] ?? 0
    }

    /// Sender-level feedback from a brief item. Returns the updated preferences (already saved).
    @discardableResult
    public static func applyFeedback(_ feedback: BriefItemFeedback, sender: String) -> BriefPreferences {
        var prefs = load()
        let key = InterestProfileStore.senderKey(sender)
        switch feedback {
        case .more:
            prefs.senderScores[key] = min(3, (prefs.senderScores[key] ?? 0) + 1)
        case .less:
            prefs.senderScores[key] = max(-3, (prefs.senderScores[key] ?? 0) - 1)
        case .excludeSender:
            if !prefs.excludedSenders.contains(key) {
                prefs.excludedSenders.append(key)
                prefs.excludedSenders.sort()
            }
        }
        prefs.save()
        return prefs
    }

    public func includes(_ section: BriefingSectionKind) -> Bool {
        !disabledSections.contains(section)
    }

    public func excludes(sender: String) -> Bool {
        excludedSenders.contains(InterestProfileStore.senderKey(sender))
    }

    private static let defaultsKey = "brief.preferences.v1"

    public static func load(_ defaults: UserDefaults = .standard) -> BriefPreferences {
        guard let data = defaults.data(forKey: defaultsKey),
              let decoded = try? JSONDecoder().decode(BriefPreferences.self, from: data) else {
            return BriefPreferences()
        }
        return decoded
    }

    public func save(_ defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(self) {
            defaults.set(data, forKey: Self.defaultsKey)
        }
    }
}

