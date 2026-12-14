//
//  ICloudConvergence.swift
//  ProjectJadeShared
//
//  Rules that make every device show the same Brief and Feed. The iCloud record is the source of
//  truth: the first device to save a day's brief (or a newsletter's Feed cards) wins, and the
//  others adopt that copy instead of keeping their own. An explicit "Regenerate" overwrites it,
//  and the other devices then pick the new copy up.
//

import Foundation

public enum BriefConvergence {
    /// After trying to save ours with "only if absent": a copy already on the server wins.
    public static func winner(ours: DailyBriefingPayload, serverExisting: DailyBriefingPayload?) -> DailyBriefingPayload {
        serverExisting ?? ours
    }

    /// What the local brief should become given today's iCloud copy, or nil to keep the local one.
    /// iCloud wins whenever it has a different run for today; local edits to the same run are kept.
    public static func replacement(
        local: DailyBriefingPayload?,
        cloud: DailyBriefingPayload?,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> DailyBriefingPayload? {
        guard let cloud, DailyBriefGeneration.isUsable(cloud, on: now, calendar: calendar) else { return nil }
        guard let local else { return cloud }
        return abs(local.generatedAt.timeIntervalSince(cloud.generatedAt)) < 0.001 ? nil : cloud
    }
}

public enum FeedConvergence {
    /// Stored stories with one email's cards replaced by iCloud's copy, in place. Nil if nothing changes.
    public static func replacing(emailId: Int, with cloudCards: [InsightCard], in stored: [InsightCard]) -> [InsightCard]? {
        guard !cloudCards.isEmpty else { return nil }
        let current = stored.filter { $0.emailId == emailId }
        guard current != cloudCards else { return nil }
        guard let firstIndex = stored.firstIndex(where: { $0.emailId == emailId }) else {
            return stored + cloudCards
        }
        var result = stored.filter { $0.emailId != emailId }
        let insertAt = stored[..<firstIndex].filter { $0.emailId != emailId }.count
        result.insert(contentsOf: cloudCards, at: insertAt)
        return result
    }
}
