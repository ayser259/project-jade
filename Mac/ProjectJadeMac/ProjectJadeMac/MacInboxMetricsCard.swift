//
//  MacInboxMetricsCard.swift
//  ProjectJadeMac
//
//  Dashboard card: inbox activity (last 14 days or by weekday). The card itself lives in
//  ProjectJadeShared so iOS and Mac share one palette-driven implementation.
//

import SwiftUI
import ProjectJadeShared

struct MacInboxMetricsCard: View {
    var body: some View {
        DashboardInboxActivityCard(chartHeight: 120)
    }
}
