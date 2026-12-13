//
//  BriefPreferences.swift
//  ProjectJadeShared
//
//  User levers for the daily brief: which sections it covers and which senders it ignores.
//

import Foundation

public struct BriefPreferences: Codable, Equatable, Sendable {
    public var disabledSections: Set<BriefingSectionKind> = []
    /// Lowercased sender addresses the brief never includes.
    public var excludedSenders: [String] = []

    public init(disabledSections: Set<BriefingSectionKind> = [], excludedSenders: [String] = []) {
        self.disabledSections = disabledSections
        self.excludedSenders = excludedSenders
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

