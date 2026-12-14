//
//  DashboardInboxActivityCard.swift
//  ProjectJadeShared
//
//  Dashboard card: inbox activity for the last 14 days, or this week vs last by weekday.
//  Shared by iOS and Mac; all colours come from the active palette.
//

import SwiftUI

public struct DashboardInboxActivityCard: View {
    private enum Range: String, CaseIterable, Hashable {
        case trailing14 = "Last 14 days"
        case weekday = "By weekday"
    }

    @Environment(\.appThemePalette) private var palette
    @State private var range: Range = .trailing14
    @State private var metric: InboxMetricsChartMetric = .received
    @State private var dayPoints: [InboxMetricsDayPoint] = []
    @State private var weekdayBuckets: [InboxMetricsWeekdayBucket] = []
    @State private var isLoading = true

    private let chartHeight: CGFloat

    public init(chartHeight: CGFloat = 120) {
        self.chartHeight = chartHeight
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            DashboardSectionTitle("Inbox activity", systemImage: "chart.bar.fill") {
                DashboardSegmentedControl(
                    selection: $range,
                    options: Range.allCases.map { ($0, $0.rawValue) },
                    fontSize: 10
                )
                .fixedSize()
            }

            DashboardTabs(
                selection: $metric,
                options: InboxMetricsChartMetric.allCases.map { ($0, $0.rawValue) }
            )

            Group {
                if isLoading {
                    ProgressView()
                        .tint(palette.accent)
                        .frame(maxWidth: .infinity, minHeight: chartHeight)
                } else if range == .trailing14 {
                    trailingChart
                } else {
                    weekdayChart
                }
            }
            .animation(.easeOut(duration: 0.2), value: range)
            .animation(.easeOut(duration: 0.2), value: metric)
        }
        .dashboardCard()
        .task { await reload() }
        .onChange(of: range) { _, _ in Task { await reload() } }
        .onChange(of: metric) { _, _ in Task { await reload() } }
        .onReceive(NotificationCenter.default.publisher(for: .inboxMetricsDidUpdate)) { _ in
            Task { await reload() }
        }
    }

    // MARK: Charts

    @ViewBuilder
    private var trailingChart: some View {
        let values = dayPoints.map(pointValue)
        if values.contains(where: { $0 > 0 }) {
            VStack(alignment: .leading, spacing: 12) {
                DashboardBarChart(values: values, labels: dayPoints.map(\.label))
                    .frame(height: chartHeight)
                trailingTotals
            }
        } else {
            emptyState
        }
    }

    @ViewBuilder
    private var weekdayChart: some View {
        if weekdayBuckets.contains(where: { $0.thisWeekValue > 0 || $0.previousWeekValue > 0 }) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 12) {
                    legendDot(palette.accent, "This week")
                    legendDot(palette.dashboardAvatar, "Previous week")
                }
                DashboardWeekdayChart(buckets: weekdayBuckets)
                    .frame(height: chartHeight)
                weekdayDeltaSummary
            }
        } else {
            emptyState
        }
    }

    private var emptyState: some View {
        VStack(spacing: 6) {
            Image(systemName: "chart.bar")
                .font(.system(size: 22))
                .foregroundStyle(palette.dashboardTertiaryText)
            Text("No activity yet")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(palette.secondaryText)
            Text("Refresh your mailbox or complete a catch-up session.")
                .font(.system(size: 12))
                .foregroundStyle(palette.dashboardTertiaryText)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, minHeight: chartHeight)
    }

    private var trailingTotals: some View {
        let received = dayPoints.reduce(0) { $0 + $1.emailsReceived }
        let reviewed = dayPoints.reduce(0) { $0 + $1.emailsReviewed }
        let minutes = dayPoints.reduce(0.0) { $0 + $1.reviewMinutes }
        return HStack(spacing: 0) {
            total("Received", "\(received)")
            total("Reviewed", "\(reviewed)")
            total("Review time", formatMinutes(minutes))
        }
    }

    private var weekdayDeltaSummary: some View {
        let delta = weekdayBuckets.reduce(0.0) { $0 + $1.thisWeekValue - $1.previousWeekValue }
        let sign = delta >= 0 ? "+" : ""
        let formatted = metric == .reviewTime ? formatMinutes(delta) : "\(Int(delta.rounded()))"
        return Text("Week over week: \(sign)\(formatted) \(metric.unitLabel)")
            .font(.system(size: 12))
            .foregroundStyle(palette.dashboardTertiaryText)
    }

    private func total(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.system(size: 11))
                .foregroundStyle(palette.dashboardTertiaryText)
            Text(value)
                .font(.system(size: 15, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(palette.primaryText)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func legendDot(_ color: Color, _ label: String) -> some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(label)
                .font(.system(size: 11))
                .foregroundStyle(palette.dashboardTertiaryText)
        }
    }

    private func pointValue(_ point: InboxMetricsDayPoint) -> Double {
        switch metric {
        case .received: return Double(point.emailsReceived)
        case .reviewed: return Double(point.emailsReviewed)
        case .reviewTime: return point.reviewMinutes
        }
    }

    private func formatMinutes(_ minutes: Double) -> String {
        let value = abs(minutes)
        let sign = minutes < 0 ? "-" : ""
        if value < 1 { return "\(sign)<1m" }
        if value < 60 { return "\(sign)\(Int(value.rounded()))m" }
        let h = Int(value) / 60
        let m = Int(value) % 60
        return m > 0 ? "\(sign)\(h)h \(m)m" : "\(sign)\(h)h"
    }

    private func reload() async {
        let points = await InboxMetricsStore.shared.last14DayPoints()
        let buckets = await InboxMetricsStore.shared.weekdayBuckets(metric: metric)
        await MainActor.run {
            dayPoints = points
            weekdayBuckets = buckets
            isLoading = false
        }
    }
}

// MARK: - Bar chart (latest bar in accent)

private struct DashboardBarChart: View {
    @Environment(\.appThemePalette) private var palette
    let values: [Double]
    let labels: [String]

    var body: some View {
        GeometryReader { geo in
            let maxVal = max(values.max() ?? 1, 1)
            let spacing: CGFloat = 4
            let count = max(values.count, 1)
            let barWidth = max(3, (geo.size.width - CGFloat(count - 1) * spacing) / CGFloat(count))
            let plotHeight = geo.size.height - 16

            HStack(alignment: .bottom, spacing: spacing) {
                ForEach(Array(values.enumerated()), id: \.offset) { index, value in
                    let isLatest = index == values.count - 1
                    VStack(spacing: 4) {
                        RoundedRectangle(cornerRadius: 3, style: .continuous)
                            .fill(isLatest ? palette.accent : palette.dashboardAvatar)
                            .frame(width: barWidth, height: max(3, CGFloat(value / maxVal) * plotHeight))
                        Group {
                            if index == 0 || isLatest || index == values.count / 2 {
                                Text(labels[index])
                                    .font(.system(size: 9))
                                    .foregroundStyle(isLatest ? palette.accent : palette.dashboardTertiaryText)
                                    .lineLimit(1)
                                    .fixedSize()
                            } else {
                                Color.clear
                            }
                        }
                        .frame(width: barWidth, height: 12)
                    }
                    .frame(maxHeight: .infinity, alignment: .bottom)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        }
    }
}

// MARK: - Weekday comparison chart

private struct DashboardWeekdayChart: View {
    @Environment(\.appThemePalette) private var palette
    let buckets: [InboxMetricsWeekdayBucket]

    var body: some View {
        GeometryReader { geo in
            let maxVal = max(
                buckets.map(\.thisWeekValue).max() ?? 1,
                buckets.map(\.previousWeekValue).max() ?? 1,
                1
            )
            let count = max(buckets.count, 1)
            let groupWidth = (geo.size.width - CGFloat(count - 1) * 6) / CGFloat(count)
            let barWidth = max(3, (groupWidth - 3) / 2)
            let plotHeight = geo.size.height - 18

            HStack(alignment: .bottom, spacing: 6) {
                ForEach(buckets) { bucket in
                    VStack(spacing: 4) {
                        HStack(alignment: .bottom, spacing: 3) {
                            RoundedRectangle(cornerRadius: 2, style: .continuous)
                                .fill(palette.dashboardAvatar)
                                .frame(width: barWidth, height: max(3, CGFloat(bucket.previousWeekValue / maxVal) * plotHeight))
                            RoundedRectangle(cornerRadius: 2, style: .continuous)
                                .fill(palette.accent)
                                .frame(width: barWidth, height: max(3, CGFloat(bucket.thisWeekValue / maxVal) * plotHeight))
                        }
                        Text(bucket.weekdaySymbol)
                            .font(.system(size: 9))
                            .foregroundStyle(palette.dashboardTertiaryText)
                    }
                    .frame(width: groupWidth)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        }
    }
}
