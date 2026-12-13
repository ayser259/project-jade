import SwiftUI
import Charts

/// Mailbox analysis screen shared by iPhone, iPad and Mac.
/// Numbers are computed locally from the cached inbox; the AI read-out runs only when tapped and is cached for the day.
public struct MailboxInsightsView: View {
    @State private var analysis: MailboxAnalysis?
    @State private var narrative: MailboxAnalysisNarrative?
    @State private var isLoading = false
    @State private var isGeneratingNarrative = false
    @State private var narrativeError: String?
    @State private var hasAIKey = false
    @ObservedObject private var flags = FeatureFlagsStore.shared

    public init() {}

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: SharedAppTheme.spacingLarge) {
                if let analysis {
                    if analysis.isEmpty {
                        emptyState
                    } else {
                        overview(analysis)
                        if flags.isLLMEnabled { aiSection(analysis) }
                        volumeSection(analysis)
                        categoriesSection(analysis)
                        if !analysis.waitingOnYou.isEmpty {
                            senderSection(
                                title: "People waiting on you",
                                subtitle: "Unread mail from real people, not newsletters.",
                                senders: analysis.waitingOnYou,
                                showUnreadOnly: true
                            )
                        }
                        if !analysis.unsubscribeCandidates.isEmpty {
                            senderSection(
                                title: "Rarely opened",
                                subtitle: "Bulk senders you almost never read. Good candidates to unsubscribe from.",
                                senders: analysis.unsubscribeCandidates,
                                showUnreadOnly: false
                            )
                        }
                        senderSection(
                            title: "Top senders",
                            subtitle: "Who fills your inbox most.",
                            senders: analysis.topSenders,
                            showUnreadOnly: false
                        )
                        Text("Based on \(analysis.totalEmails) emails from the last \(analysis.windowDays) days across \(analysis.accountCount) account\(analysis.accountCount == 1 ? "" : "s"). Calculated on this device.")
                            .font(.caption)
                            .secondaryText()
                    }
                } else {
                    ProgressView("Analyzing your inbox…")
                        .frame(maxWidth: .infinity, minHeight: 200)
                }
            }
            .padding(SharedAppTheme.spacingMedium)
            .frame(maxWidth: 820, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .background(SharedAppTheme.primaryBackground)
        .navigationTitle("Mailbox Analysis")
        .task { await load() }
        .refreshable { await load() }
    }

    // MARK: - Sections

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "tray")
                .font(.system(size: 36))
                .secondaryText()
            Text("No recent mail to analyze")
                .font(SharedAppTheme.headline)
                .primaryText()
            Text("Once your inbox syncs, you'll see volume, top senders and what's going unread.")
                .font(.subheadline)
                .secondaryText()
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, minHeight: 240)
    }

    private func overview(_ analysis: MailboxAnalysis) -> some View {
        let columns = [GridItem(.adaptive(minimum: 150), spacing: 12)]
        return LazyVGrid(columns: columns, spacing: 12) {
            statTile(value: "\(analysis.totalEmails)", label: "Emails, \(analysis.windowDays) days")
            statTile(value: percent(analysis.unreadRatio), label: "Still unread")
            statTile(value: percent(analysis.bulkShare), label: "Newsletters & bulk")
            statTile(value: weekTrend(analysis), label: "This week vs last")
        }
    }

    private func statTile(value: String, label: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(value)
                .font(.title2.weight(.bold).monospacedDigit())
                .primaryText()
            Text(label)
                .font(.caption)
                .secondaryText()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: SharedAppTheme.cornerRadiusMedium)
                .fill(SharedAppTheme.cardBackground)
        )
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private func aiSection(_ analysis: MailboxAnalysis) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if let narrative {
                Label(narrative.headline, systemImage: "sparkles")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(SharedAppTheme.accent)
                ForEach(narrative.observations, id: \.self) { line in
                    HStack(alignment: .top, spacing: 6) {
                        Text("•").secondaryText()
                        Text(line).font(.subheadline).primaryText()
                    }
                }
                if !narrative.recommendations.isEmpty {
                    Divider()
                    ForEach(narrative.recommendations, id: \.self) { rec in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(rec.title).font(.subheadline.weight(.semibold)).primaryText()
                            Text(rec.detail).font(.caption).secondaryText()
                        }
                    }
                }
            } else if isGeneratingNarrative {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Writing your inbox read-out…").font(.subheadline).secondaryText()
                }
            } else if hasAIKey {
                Button {
                    Task { await generateNarrative(analysis) }
                } label: {
                    Label("Get AI read-out", systemImage: "sparkles")
                        .font(.subheadline.weight(.semibold))
                }
                .buttonStyle(.borderedProminent)
                .tint(SharedAppTheme.accent)
                .accessibilityHint("Sends these totals, not your emails, to your AI provider")
                Text("Sends only these totals and sender names to your AI provider, once a day at most.")
                    .font(.caption)
                    .secondaryText()
                if let narrativeError {
                    Text(narrativeError).font(.caption).foregroundStyle(.red)
                }
            }
        }
        .padding(hasAIKey || narrative != nil || isGeneratingNarrative ? 14 : 0)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: SharedAppTheme.cornerRadiusMedium)
                .fill(SharedAppTheme.accent.opacity(hasAIKey || narrative != nil ? 0.08 : 0))
        )
    }

    private func volumeSection(_ analysis: MailboxAnalysis) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionHeader("Daily volume", subtitle: busiestHourText(analysis))
            Chart(analysis.dailyVolume) { day in
                BarMark(
                    x: .value("Day", day.date, unit: .day),
                    y: .value("Emails", day.count)
                )
                .foregroundStyle(SharedAppTheme.accent.gradient)
                .cornerRadius(3)
            }
            .chartXAxis {
                AxisMarks(values: .stride(by: .day, count: 3)) { _ in
                    AxisValueLabel(format: .dateTime.month(.abbreviated).day())
                }
            }
            .frame(height: 160)
            .accessibilityLabel("Emails received per day over the last two weeks")
        }
    }

    private func categoriesSection(_ analysis: MailboxAnalysis) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionHeader("Where it lands", subtitle: nil)
            ForEach(analysis.categories) { category in
                let share = analysis.totalEmails == 0 ? 0 : Double(category.count) / Double(analysis.totalEmails)
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(category.name).font(.subheadline).primaryText()
                        Spacer()
                        Text("\(category.count) · \(category.unread) unread")
                            .font(.caption.monospacedDigit())
                            .secondaryText()
                    }
                    GeometryReader { proxy in
                        ZStack(alignment: .leading) {
                            Capsule().fill(SharedAppTheme.secondaryBackground)
                            Capsule().fill(SharedAppTheme.accent.opacity(0.75))
                                .frame(width: max(4, proxy.size.width * share))
                        }
                    }
                    .frame(height: 6)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }

    private func senderSection(title: String, subtitle: String, senders: [MailboxSenderStat], showUnreadOnly: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionHeader(title, subtitle: subtitle)
            VStack(spacing: 0) {
                ForEach(Array(senders.enumerated()), id: \.element.id) { index, sender in
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(sender.name).font(.subheadline).primaryText().lineLimit(1)
                            if sender.name != sender.email {
                                Text(sender.email).font(.caption2).secondaryText().lineLimit(1)
                            }
                        }
                        Spacer()
                        Text(showUnreadOnly ? "\(sender.unread) unread" : "\(sender.total) · \(percent(sender.unreadRatio)) unread")
                            .font(.caption.monospacedDigit())
                            .secondaryText()
                    }
                    .padding(.vertical, 8)
                    .padding(.horizontal, 12)
                    .accessibilityElement(children: .combine)
                    if index < senders.count - 1 {
                        Divider().padding(.leading, 12)
                    }
                }
            }
            .background(
                RoundedRectangle(cornerRadius: SharedAppTheme.cornerRadiusMedium)
                    .fill(SharedAppTheme.cardBackground)
            )
        }
    }

    private func sectionHeader(_ title: String, subtitle: String?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(SharedAppTheme.headline).primaryText()
            if let subtitle {
                Text(subtitle).font(.caption).secondaryText()
            }
        }
    }

    // MARK: - Formatting

    private func percent(_ value: Double) -> String {
        "\(Int((value * 100).rounded()))%"
    }

    private func weekTrend(_ analysis: MailboxAnalysis) -> String {
        guard let change = analysis.weekOverWeekChange else { return "\(analysis.lastSevenDays)" }
        let pct = Int((change * 100).rounded())
        return pct >= 0 ? "+\(pct)%" : "\(pct)%"
    }

    private func busiestHourText(_ analysis: MailboxAnalysis) -> String? {
        guard let hour = analysis.busiestHour,
              let date = Calendar.current.date(bySettingHour: hour, minute: 0, second: 0, of: Date()) else { return nil }
        return "Most mail arrives around \(date.formatted(date: .omitted, time: .shortened))."
    }

    // MARK: - Loading

    private func load() async {
        guard !isLoading else { return }
        isLoading = true
        analysis = await MailboxAnalysisEngine.analyzeCachedInbox()
        narrative = MailboxAnalysisEngine.cachedNarrative()
        hasAIKey = await LLMProviderRouter.shared.hasSelectedProviderAPIKey()
        isLoading = false
    }

    private func generateNarrative(_ analysis: MailboxAnalysis) async {
        isGeneratingNarrative = true
        narrativeError = nil
        do {
            narrative = try await MailboxAnalysisEngine.generateNarrative(for: analysis)
        } catch {
            narrativeError = error.localizedDescription
        }
        isGeneratingNarrative = false
    }
}
