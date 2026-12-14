//
//  FeatureRefreshCenter.swift
//  ProjectJadeShared
//
//  Last-refreshed times and refresh requests for Catch Up, Stories and Brief,
//  so the sidebar can show status and trigger a refresh for each one.
//

import Foundation
import Combine

public enum RefreshableFeature: String, CaseIterable, Sendable {
    case catchUp
    case stories
    case brief
}

@MainActor
public final class FeatureRefreshCenter: ObservableObject {
    public static let shared = FeatureRefreshCenter()

    @Published public private(set) var lastRefreshed: [RefreshableFeature: Date] = [:]
    @Published public private(set) var inFlight: Set<RefreshableFeature> = []
    /// Refreshes asked for from the sidebar that the feature's screen has not picked up yet.
    @Published public private(set) var pending: Set<RefreshableFeature> = []

    private let defaults: UserDefaults
    private static func key(_ feature: RefreshableFeature) -> String {
        "featureRefresh.lastRefreshed.\(feature.rawValue)"
    }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        for feature in RefreshableFeature.allCases {
            let stamp = defaults.double(forKey: Self.key(feature))
            if stamp > 0 {
                lastRefreshed[feature] = Date(timeIntervalSince1970: stamp)
            }
        }
    }

    /// Ask a feature's screen to refresh (an explicit user tap, so cloud AI may run).
    public func request(_ feature: RefreshableFeature) {
        pending.insert(feature)
    }

    /// Returns true once per request; the screen then runs a forced refresh.
    public func consumeRequest(_ feature: RefreshableFeature) -> Bool {
        pending.remove(feature) != nil
    }

    public func began(_ feature: RefreshableFeature) {
        inFlight.insert(feature)
    }

    public func finished(_ feature: RefreshableFeature, at date: Date = Date()) {
        inFlight.remove(feature)
        record(feature, at: date)
    }

    /// Records a refresh time that happened earlier (e.g. a cached brief's generation time) if it is newer.
    public func recordIfNewer(_ feature: RefreshableFeature, at date: Date) {
        if let existing = lastRefreshed[feature], existing >= date { return }
        record(feature, at: date)
    }

    private func record(_ feature: RefreshableFeature, at date: Date) {
        lastRefreshed[feature] = date
        defaults.set(date.timeIntervalSince1970, forKey: Self.key(feature))
    }

    /// Compact relative time for sidebar status rows: "Just now", "5m ago", "3h ago", "2d ago", "Never".
    public static func shortRelative(_ date: Date?, now: Date = Date()) -> String {
        guard let date else { return "Never" }
        let seconds = max(0, Int(now.timeIntervalSince(date)))
        if seconds < 60 { return "Just now" }
        if seconds < 3600 { return "\(seconds / 60)m ago" }
        if seconds < 86_400 { return "\(seconds / 3600)h ago" }
        return "\(seconds / 86_400)d ago"
    }
}
