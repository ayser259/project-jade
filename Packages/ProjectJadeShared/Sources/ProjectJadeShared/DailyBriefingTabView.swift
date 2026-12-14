import Foundation
import SwiftUI

/// Inline Brief tab: loads cached briefing, runs LLM once per day (or on refresh), persists to UserDefaults.
public struct DailyBriefingTabView: View {
    let allEmails: [EmailListItem]
    let onItemTap: (DailyBriefingItem) -> Void
    let onOpenLLMSettings: () -> Void
    /// False where the sidebar already offers Brief's refresh (Mac, iPad).
    let showsToolbarRefresh: Bool

    @ObservedObject private var refreshCenter = FeatureRefreshCenter.shared
    @State private var payload: DailyBriefingPayload?
    @State private var isLoading = true
    @State private var isRefreshing = false
    @State private var briefCapability: AIGenerationCapability = .onDeviceUnavailable
    @State private var showFeatureSettings = false

    public init(
        allEmails: [EmailListItem],
        onItemTap: @escaping (DailyBriefingItem) -> Void,
        onOpenLLMSettings: @escaping () -> Void,
        showsToolbarRefresh: Bool = true
    ) {
        self.allEmails = allEmails
        self.onItemTap = onItemTap
        self.onOpenLLMSettings = onOpenLLMSettings
        self.showsToolbarRefresh = showsToolbarRefresh
    }

    public var body: some View {
        ZStack {
            SharedAppTheme.primaryBackground
                #if os(iOS)
                .ignoresSafeArea()
                #endif

            if isLoading {
                ProgressView("Loading briefing…")
                    .tint(SharedAppTheme.accent)
            } else if !briefCapability.allowsGeneration, payload == nil {
                LLMUpsellView(
                    title: briefCapability.upsellTitle,
                    subtitle: briefCapability.upsellSubtitle,
                    actionTitle: briefCapability.upsellActionTitle,
                    onAction: onOpenLLMSettings
                )
            } else if let payload {
                DailyBriefingContent(payload: payload, onItemTap: onItemTap) { item, feedback in
                    applyFeedback(feedback, to: item)
                }
            } else if isRefreshing || refreshCenter.inFlight.contains(.brief) {
                ProgressView("Generating brief…")
                    .tint(SharedAppTheme.accent)
            } else {
                VStack(spacing: SharedAppTheme.spacingMedium) {
                    Text("No briefing yet")
                        .font(SharedAppTheme.title3)
                        .foregroundStyle(SharedAppTheme.primaryText)
                    Text("Tap refresh to generate your briefing.")
                        .font(SharedAppTheme.body)
                        .foregroundStyle(SharedAppTheme.secondaryText)
                }
            }
        }
        .navigationTitle("Daily Briefing")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    showFeatureSettings = true
                } label: {
                    Image(systemName: "gearshape")
                }
                .help("Brief settings")
                .accessibilityLabel("Brief settings")
            }
            if showsToolbarRefresh {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        Task { await loadOrGenerate(forceRefresh: true) }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .disabled(isRefreshing || refreshCenter.inFlight.contains(.brief) || !briefCapability.allowsGeneration)
                    .help("Regenerate brief")
                }
            }
        }
        .sheet(isPresented: $showFeatureSettings) {
            NavigationStack {
                SettingsBriefPluginView()
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { showFeatureSettings = false }
                        }
                    }
            }
            #if os(macOS)
            .frame(minWidth: 520, minHeight: 600)
            #endif
        }
        .task {
            let forced = refreshCenter.consumeRequest(.brief)
            await loadOrGenerate(forceRefresh: forced)
        }
        .onReceive(refreshCenter.$pending) { pending in
            guard pending.contains(.brief), refreshCenter.consumeRequest(.brief) else { return }
            Task { await loadOrGenerate(forceRefresh: true) }
        }
        .onReceive(NotificationCenter.default.publisher(for: .briefingPayloadDidPersist)) { _ in
            // A brief from the daily run, the Dashboard or another device: show it in place.
            if let latest = DailyBriefGeneration.persistedPayload() {
                payload = latest
                isLoading = false
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .llmAPIKeyChanged)) { _ in
            Task { await loadOrGenerate(forceRefresh: false) }
        }
        .onReceive(NotificationCenter.default.publisher(for: .claudeAPIKeyChanged)) { _ in
            Task { await loadOrGenerate(forceRefresh: false) }
        }
    }

    private func loadOrGenerate(forceRefresh: Bool) async {
        let capability = await LLMProviderRouter.shared.briefGenerationCapability()
        await MainActor.run {
            briefCapability = capability
        }

        if case .missingAPIKey = capability {
            UserDefaults.standard.removeObject(forKey: DailyBriefingDefaults.persistedPayloadKey)
            await MainActor.run {
                isLoading = false
                payload = nil
            }
            return
        }

        if let data = UserDefaults.standard.data(forKey: DailyBriefingDefaults.persistedPayloadKey),
           let cached = try? JSONDecoder().decode(DailyBriefingPayload.self, from: data) {
            await MainActor.run {
                payload = cached
                refreshCenter.recordIfNewer(.brief, at: cached.generatedAt)
            }
        }

        await MainActor.run {
            isLoading = false
        }

        guard capability.allowsGeneration else {
            return
        }

        // A failed run from an older build left an empty "Couldn't generate" brief; don't count it.
        let ranToday = payload.map {
            Calendar.current.isDateInToday($0.generatedAt) && !$0.introText.hasPrefix("Couldn't generate")
        } ?? false
        if !forceRefresh, ranToday {
            return
        }
        if !forceRefresh, let shared = await DailyBriefingEngine.shared.sharedPayloadForToday() {
            // Already made today on another device: reuse it instead of generating again.
            await persistLocal(shared)
            await MainActor.run {
                payload = shared
                refreshCenter.recordIfNewer(.brief, at: shared.generatedAt)
            }
            return
        }

        await MainActor.run {
            isRefreshing = true
            refreshCenter.began(.brief)
        }
        let built = await DailyBriefingEngine.shared.buildPayload(from: allEmails, sinceDate: nil)
        await persistLocal(built)
        await MainActor.run {
            payload = built
            isRefreshing = false
            refreshCenter.finished(.brief, at: built.generatedAt)
        }
    }

    /// More / Less / Exclude Sender from a brief item. Less and Exclude take that sender's items out now;
    /// all three shape the next brief.
    private func applyFeedback(_ feedback: BriefItemFeedback, to item: DailyBriefingItem) {
        BriefPreferences.applyFeedback(feedback, sender: item.sender)
        guard feedback != .more, let current = payload else { return }
        let key = InterestProfileStore.senderKey(item.sender)
        let sections = current.sections.compactMap { section -> DailyBriefingSection? in
            let kept = section.items.filter { InterestProfileStore.senderKey($0.sender) != key }
            return kept.isEmpty ? nil : DailyBriefingSection(kind: section.kind, title: section.title, items: kept)
        }
        let updated = DailyBriefingPayload(
            generatedAt: current.generatedAt,
            sinceDate: current.sinceDate,
            introText: current.introText,
            sections: sections
        )
        payload = updated
        Task { await persistLocal(updated) }
    }

    private func persistLocal(_ p: DailyBriefingPayload) async {
        if let data = try? JSONEncoder().encode(p) {
            UserDefaults.standard.set(data, forKey: DailyBriefingDefaults.persistedPayloadKey)
        }
        UserDefaults.standard.set(Date(), forKey: DailyBriefingDefaults.lastCheckDateKey)
        NotificationCenter.default.post(name: .briefingPayloadDidPersist, object: nil)
    }
}
