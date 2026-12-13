import SwiftUI

/// Compact AI summary strip shown above an email body (Catch Up, thread reader, Mac mail).
///
/// - On-device model available: summary loads automatically (free).
/// - Cloud only: shows a "Summarize" button; tokens are spent only on tap. Results are cached per email.
public struct EmailAISummaryBar: View {
    let email: EmailDetail

    @ObservedObject private var flags = FeatureFlagsStore.shared
    @State private var summary: EmailAISummary?
    @State private var isLoading = false
    @State private var isExpanded = true
    @State private var errorText: String?
    @State private var canSummarize = false

    public init(email: EmailDetail) {
        self.email = email
    }

    public var body: some View {
        Group {
            if flags.showsEmailSummary {
                content
                    .task(id: email.gmail_id) { await loadInitial() }
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        if let summary {
            summaryCard(summary)
        } else if isLoading {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Summarizing…")
                    .font(.caption)
                    .secondaryText()
                Spacer()
            }
            .padding(.horizontal, SharedAppTheme.spacingMedium)
            .padding(.vertical, 8)
            .background(SharedAppTheme.secondaryBackground.opacity(0.5))
        } else if canSummarize {
            HStack(spacing: 8) {
                Button {
                    Task { await summarizeOnTap() }
                } label: {
                    Label("Summarize", systemImage: "sparkles")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(SharedAppTheme.accent)
                }
                .buttonStyle(.plain)
                .accessibilityHint("Uses your AI provider to summarize this email")
                if let errorText {
                    Text(errorText)
                        .font(.caption2)
                        .secondaryText()
                        .lineLimit(2)
                }
                Spacer()
            }
            .padding(.horizontal, SharedAppTheme.spacingMedium)
            .padding(.vertical, 8)
            .background(SharedAppTheme.secondaryBackground.opacity(0.5))
        }
    }

    private func summaryCard(_ summary: EmailAISummary) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                withAnimation(.easeInOut(duration: 0.15)) { isExpanded.toggle() }
            } label: {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "sparkles")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(SharedAppTheme.accent)
                        .padding(.top, 2)
                    Text(summary.tldr)
                        .font(.subheadline)
                        .primaryText()
                        .multilineTextAlignment(.leading)
                        .lineLimit(isExpanded ? nil : 1)
                    Spacer(minLength: 4)
                    urgencyChip(summary)
                    Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                        .font(.caption2.weight(.semibold))
                        .secondaryText()
                        .padding(.top, 3)
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel("AI summary: \(summary.tldr)")
            .accessibilityHint(isExpanded ? "Collapse summary" : "Expand summary")

            if isExpanded {
                if !summary.keyPoints.isEmpty {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(Array(summary.keyPoints.enumerated()), id: \.offset) { _, point in
                            HStack(alignment: .top, spacing: 6) {
                                Text("•").secondaryText()
                                Text(point)
                                    .font(.caption)
                                    .primaryText()
                                    .multilineTextAlignment(.leading)
                            }
                        }
                    }
                    .padding(.leading, 22)
                }
                HStack(spacing: 6) {
                    Image(systemName: summary.needsReply ? "arrowshape.turn.up.left.fill" : "checkmark.circle")
                        .font(.caption2)
                        .foregroundStyle(SharedAppTheme.accent)
                    Text(summary.suggestedAction)
                        .font(.caption.weight(.medium))
                        .primaryText()
                    Spacer()
                    Text(summary.source == .onDevice ? "On device" : "AI")
                        .font(.caption2)
                        .secondaryText()
                }
                .padding(.leading, 22)
            }
        }
        .padding(.horizontal, SharedAppTheme.spacingMedium)
        .padding(.vertical, 10)
        .background(SharedAppTheme.accent.opacity(0.08))
    }

    @ViewBuilder
    private func urgencyChip(_ summary: EmailAISummary) -> some View {
        if summary.urgency == .high {
            Text("Urgent")
                .font(.caption2.weight(.bold))
                .foregroundStyle(.white)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Capsule().fill(Color.red.opacity(0.85)))
        }
    }

    private func loadInitial() async {
        summary = nil
        errorText = nil
        if let cached = await EmailSummaryService.shared.cachedSummary(gmailId: email.gmail_id) {
            summary = cached
            return
        }
        if OnDeviceLanguageModel.isAvailable {
            isLoading = true
            summary = await EmailSummaryService.shared.autoSummary(for: email)
            isLoading = false
            canSummarize = summary == nil
            return
        }
        // Cloud only: offer the button when a key exists; never run automatically.
        canSummarize = await LLMProviderRouter.shared.hasUsableAPIKeyForQuickReply()
    }

    private func summarizeOnTap() async {
        isLoading = true
        errorText = nil
        let result = await EmailSummaryService.shared.summarize(email, allowCloud: true)
        isLoading = false
        if let result {
            summary = result
        } else {
            errorText = await EmailSummaryService.shared.lastErrorMessage ?? "Couldn't summarize this email."
        }
    }
}
