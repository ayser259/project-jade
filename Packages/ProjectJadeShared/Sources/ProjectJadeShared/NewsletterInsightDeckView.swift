import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

private enum StoriesSubRoute: Hashable {
    case bookmarked
}

public struct NewsletterInsightDeckView: View {
    let emails: [EmailListItem]
    let onDiveDeeper: (Int) -> Void
    let onOpenLLMSettings: () -> Void
    /// False where the sidebar already offers Stories' refresh (Mac, iPad).
    let showsToolbarRefresh: Bool

    @ObservedObject private var refreshCenter = FeatureRefreshCenter.shared
    @State private var cards: [InsightCard] = []
    @State private var bookmarkedIds: Set<Int> = []
    @State private var isLoading = true
    @State private var storiesCapability: AIGenerationCapability = .onDeviceUnavailable
    @State private var isRefreshingStories = false
    @State private var refreshGeneration = 0
    @State private var refreshTask: Task<Void, Never>?
    @State private var aiStatusMessage: String?
    @State private var senderToExclude: SenderStoryGroup?
    @State private var digests: [String: String] = [:]
    @State private var showFeatureSettings = false

    private var senderGroups: [SenderStoryGroup] { SenderStoryGroup.groups(from: cards) }

    #if os(iOS)
    private let impact = UIImpactFeedbackGenerator(style: .light)
    #endif

    public init(
        emails: [EmailListItem],
        onDiveDeeper: @escaping (Int) -> Void,
        onOpenLLMSettings: @escaping () -> Void,
        showsToolbarRefresh: Bool = true
    ) {
        self.emails = emails
        self.onDiveDeeper = onDiveDeeper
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
                ProgressView("Building your Feed...")
                    .tint(SharedAppTheme.accent)
            } else if !storiesCapability.allowsGeneration, cards.isEmpty {
                LLMUpsellView(
                    title: storiesCapability.upsellTitle,
                    subtitle: storiesCapability.upsellSubtitle,
                    actionTitle: storiesCapability.upsellActionTitle,
                    onAction: onOpenLLMSettings
                )
            } else if cards.isEmpty {
                VStack(spacing: SharedAppTheme.spacingMedium) {
                    Text("Nothing in your Feed right now")
                        .font(SharedAppTheme.title3)
                        .foregroundStyle(SharedAppTheme.primaryText)
                    Text("New items appear as newsletters are processed. Pull to refresh if you expect more.")
                        .font(SharedAppTheme.body)
                        .foregroundStyle(SharedAppTheme.secondaryText)
                    if let aiStatusMessage {
                        Text(aiStatusMessage)
                            .font(SharedAppTheme.caption)
                            .foregroundStyle(SharedAppTheme.secondaryText)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, SharedAppTheme.spacingLarge)
                    }
                }
            } else {
                ScrollView {
                    VStack(spacing: SharedAppTheme.spacingMedium) {
                        HStack {
                            Text("\(senderGroups.count) \(senderGroups.count == 1 ? "sender" : "senders")")
                                .font(SharedAppTheme.headline)
                                .foregroundStyle(SharedAppTheme.accent)
                            if isRefreshingStories {
                                Text("Generating...")
                                    .font(SharedAppTheme.caption)
                                    .foregroundStyle(SharedAppTheme.secondaryText)
                            }
                            Spacer()
                        }
                        .padding(.top, SharedAppTheme.spacingSmall)
                        if let aiStatusMessage {
                            Text(aiStatusMessage)
                                .font(SharedAppTheme.caption)
                                .foregroundStyle(SharedAppTheme.secondaryText)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }

                        ForEach(senderGroups) { group in
                            senderCard(group)
                        }
                    }
                    .padding(.horizontal, SharedAppTheme.spacingMedium)
                }
                .padding(.bottom, SharedAppTheme.spacingLarge)
            }
        }
        .navigationTitle("Feed")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    showFeatureSettings = true
                } label: {
                    Image(systemName: "gearshape")
                }
                .help("Feed settings")
                .accessibilityLabel("Feed settings")
                if showsToolbarRefresh {
                    Button {
                        scheduleRefreshContent(forceRefresh: true)
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .disabled(isRefreshingStories || !storiesCapability.allowsGeneration)
                    .help("Refresh Feed")
                }
                NavigationLink(value: StoriesSubRoute.bookmarked) {
                    Image(systemName: "bookmark.fill")
                }
            }
        }
        .confirmationDialog(
            "Exclude \(senderToExclude?.displayName ?? "sender") from your Feed?",
            isPresented: Binding(
                get: { senderToExclude != nil },
                set: { if !$0 { senderToExclude = nil } }
            ),
            titleVisibility: .visible,
            presenting: senderToExclude
        ) { group in
            Button("Exclude Sender", role: .destructive) {
                Task { await excludeSender(group) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("New newsletters from this sender won't appear in your Feed, and their current items are removed. You can undo this in Settings → Core Plugins → Feed settings.")
        }
        .sheet(isPresented: $showFeatureSettings) {
            NavigationStack {
                SettingsStoriesPluginView()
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
        .navigationDestination(for: StoriesSubRoute.self) { route in
            switch route {
            case .bookmarked:
                StoriesBookmarkedDeckView(onDiveDeeper: onDiveDeeper)
            }
        }
        .task {
            scheduleRefreshContent(forceRefresh: refreshCenter.consumeRequest(.stories))
        }
        .onReceive(refreshCenter.$pending) { pending in
            guard pending.contains(.stories), refreshCenter.consumeRequest(.stories) else { return }
            scheduleRefreshContent(forceRefresh: true)
        }
        .task(id: senderGroups.map(\.digestKey)) {
            await loadDigests()
        }
        .onChange(of: emailsInputRevision) { _, _ in
            scheduleRefreshContent(forceRefresh: false)
        }
        .onReceive(NotificationCenter.default.publisher(for: .llmAPIKeyChanged)) { _ in
            scheduleRefreshContent(forceRefresh: false)
        }
        .onReceive(NotificationCenter.default.publisher(for: .claudeAPIKeyChanged)) { _ in
            scheduleRefreshContent(forceRefresh: false)
        }
        .onReceive(NotificationCenter.default.publisher(for: .feedStateDidChangeFromCloud)) { _ in
            // Read or bookmarked on another device: show the same cards here, no regeneration.
            Task {
                let latest = await StoriesFeedStore.shared.stories()
                await reloadBookmarkIds()
                await MainActor.run { cards = latest }
            }
        }
    }

    /// Changes when the inbox list gains new mail so Mac/iOS can re-run story generation after a mailbox refresh.
    private var emailsInputRevision: String {
        guard let newest = emails.first else { return "empty" }
        return "\(emails.count)|\(newest.id)|\(newest.received_at)"
    }

    private func senderCard(_ group: SenderStoryGroup) -> some View {
        let isBookmarked = group.stories.allSatisfy { bookmarkedIds.contains($0.id) }
        let overview: String? = digests[group.id] ?? (group.stories.count == 1 ? group.stories.first?.summary : nil)
        let themes = group.stories.reduce(into: [String]()) { tags, story in
            let tag = "#\(story.theme.tag)"
            if !tags.contains(tag) { tags.append(tag) }
        }

        return VStack(alignment: .leading, spacing: SharedAppTheme.spacingMedium) {
            HStack(alignment: .firstTextBaseline, spacing: SharedAppTheme.spacingSmall) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(group.displayName)
                        .font(SharedAppTheme.title3)
                        .foregroundStyle(SharedAppTheme.primaryText)
                        .lineLimit(1)
                    Text("\(group.emailCount) \(group.emailCount == 1 ? "email" : "emails") · \(themes.prefix(3).joined(separator: " "))")
                        .font(SharedAppTheme.caption)
                        .foregroundStyle(SharedAppTheme.accent)
                        .lineLimit(1)
                }
                Spacer()
                Button {
                    Task { await toggleBookmark(group, isBookmarked: isBookmarked) }
                } label: {
                    Image(systemName: isBookmarked ? "bookmark.fill" : "bookmark")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(SharedAppTheme.accent)
                }
                .buttonStyle(.plain)
                .help(isBookmarked ? "Remove bookmark" : "Bookmark")
                Button {
                    Task { await markDone(group) }
                } label: {
                    Image(systemName: "checkmark.circle")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(SharedAppTheme.accent)
                }
                .buttonStyle(.plain)
                .help("Mark as read")
            }

            if let overview {
                Text(overview)
                    .font(SharedAppTheme.body)
                    .foregroundStyle(SharedAppTheme.primaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if group.stories.count > 1 || overview == nil {
                VStack(spacing: 0) {
                    ForEach(Array(group.stories.enumerated()), id: \.element.id) { index, story in
                        if index > 0 {
                            Divider().opacity(0.3)
                        }
                        topicRow(story)
                    }
                }
            } else if let only = group.stories.first {
                topicRow(only, compact: true)
            }

            HStack(spacing: SharedAppTheme.spacingSmall) {
                Button("See Less (-)") {
                    Task { await applyFeedback(.less, for: group) }
                }
                .buttonStyle(.bordered)

                Button("See More (+)") {
                    Task { await applyFeedback(.more, for: group) }
                }
                .buttonStyle(.bordered)

                Spacer()

                Button {
                    senderToExclude = group
                } label: {
                    Label("Exclude Sender", systemImage: "person.crop.circle.badge.minus")
                }
                .buttonStyle(.bordered)
                .help("Stop showing in your Feed: \(group.displayName)")
            }
        }
        .padding(SharedAppTheme.spacingMedium)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(SharedAppTheme.secondaryBackground)
        .cornerRadius(SharedAppTheme.cornerRadiusLarge)
        .overlay(
            RoundedRectangle(cornerRadius: SharedAppTheme.cornerRadiusLarge)
                .stroke(Color.white.opacity(0.1), lineWidth: 1)
        )
    }

    /// One topic from the sender; the chevron opens the source email.
    private func topicRow(_ story: InsightCard, compact: Bool = false) -> some View {
        Button {
            onDiveDeeper(story.emailId)
        } label: {
            HStack(alignment: .center, spacing: SharedAppTheme.spacingSmall) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(story.subject)
                        .font(SharedAppTheme.subheadline.weight(.semibold))
                        .foregroundStyle(SharedAppTheme.primaryText)
                        .lineLimit(1)
                    if !compact {
                        Text(story.summary)
                            .font(SharedAppTheme.caption)
                            .foregroundStyle(SharedAppTheme.secondaryText)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                    } else {
                        Text("Open email")
                            .font(SharedAppTheme.caption)
                            .foregroundStyle(SharedAppTheme.secondaryText)
                    }
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(SharedAppTheme.secondaryText)
            }
            .padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Open this email")
    }

    private func loadDigests() async {
        for group in senderGroups where group.stories.count > 1 && digests[group.id] == nil {
            if Task.isCancelled { return }
            if let digest = await SenderDigestStore.shared.digest(for: group) {
                await MainActor.run { digests[group.id] = digest }
            }
        }
    }

    private func toggleBookmark(_ group: SenderStoryGroup, isBookmarked: Bool) async {
        for story in group.stories {
            if isBookmarked {
                await StoriesFeedStore.shared.unbookmarkStory(storyId: story.id)
            } else {
                await StoriesFeedStore.shared.bookmarkStory(storyId: story.id)
            }
        }
        await reloadBookmarkIds()
        let remaining = await StoriesFeedStore.shared.stories()
        await MainActor.run { cards = remaining }
    }

    private func markDone(_ group: SenderStoryGroup) async {
        for story in group.stories {
            await StoriesFeedStore.shared.markReviewed(storyId: story.id)
        }
        let remaining = await StoriesFeedStore.shared.stories()
        await MainActor.run { cards = remaining }
    }

    private func applyFeedback(_ type: InterestSignalType, for group: SenderStoryGroup) async {
        guard let first = group.stories.first else { return }
        let signal = InterestSignal(
            timestamp: Date(),
            signalType: type,
            themeTag: first.theme.tag,
            sender: first.sender
        )
        await InterestProfileStore.shared.applySignal(signal)

        #if os(iOS)
        await MainActor.run {
            impact.impactOccurred()
        }
        #endif
    }

    private func excludeSender(_ group: SenderStoryGroup) async {
        guard let first = group.stories.first else { return }
        await InterestProfileStore.shared.excludeSender(first.sender)
        await StoriesFeedStore.shared.removeStories(fromSender: group.id)
        let remaining = await StoriesFeedStore.shared.stories()
        await MainActor.run {
            cards = remaining
            senderToExclude = nil
        }
    }

    private func reloadBookmarkIds() async {
        let ids = await StoriesFeedStore.shared.bookmarkedStoryIdSet()
        await MainActor.run {
            bookmarkedIds = ids
        }
    }

    @MainActor
    private func scheduleRefreshContent(forceRefresh: Bool) {
        refreshGeneration += 1
        let generation = refreshGeneration
        refreshTask?.cancel()
        refreshTask = Task {
            await refreshContent(generation: generation, forceRefresh: forceRefresh)
        }
    }

    private func refreshContent(generation: Int, forceRefresh: Bool) async {
        if forceRefresh {
            await MainActor.run { refreshCenter.began(.stories) }
        }
        #if os(iOS)
        impact.prepare()
        #endif

        let persistedStories = await StoriesFeedStore.shared.stories()
        await reloadBookmarkIds()
        guard !Task.isCancelled, isLatestRefresh(generation) else { return }
        await MainActor.run {
            cards = persistedStories
            isLoading = persistedStories.isEmpty
            isRefreshingStories = false
            aiStatusMessage = nil
        }

        let capability = await LLMProviderRouter.shared.storiesGenerationCapability()
        var loadedStories: [InsightCard] = persistedStories
        if capability.allowsGeneration {
            let promptStates = await StoriesFeedStore.shared.promptStates()
            let candidates = await InsightEngine.shared.selectUnpromptedCandidates(
                from: emails,
                promptStates: promptStates
            )
            guard !Task.isCancelled, isLatestRefresh(generation) else { return }

            let shouldRunLLM = !candidates.isEmpty

            if shouldRunLLM {
                await MainActor.run {
                    isRefreshingStories = true
                    refreshCenter.began(.stories)
                }
                let batch = await InsightEngine.shared.generateBatch(from: candidates)
                guard !Task.isCancelled, isLatestRefresh(generation) else { return }
                for outcome in batch.outcomes {
                    await StoriesFeedStore.shared.applyPromptOutcome(outcome)
                }
                if !batch.cards.isEmpty {
                    await StoriesFeedStore.shared.appendStories(batch.cards)
                    loadedStories = await StoriesFeedStore.shared.stories()
                }
                if !batch.cards.isEmpty {
                    await StoriesFeedStore.shared.setLastGeneratedAt(Date())
                }
                await MainActor.run {
                    isRefreshingStories = false
                    if batch.fallbackCount > 0 {
                        aiStatusMessage = "AI couldn't read \(batch.fallbackCount) newsletter\(batch.fallbackCount == 1 ? "" : "s") right now. They'll be retried automatically."
                    } else {
                        aiStatusMessage = nil
                    }
                }
            }
        }
        await MainActor.run {
            storiesCapability = capability
            cards = loadedStories
            isLoading = false
            isRefreshingStories = false
            if forceRefresh || refreshCenter.inFlight.contains(.stories) {
                refreshCenter.finished(.stories)
            }
        }
    }

    private func isLatestRefresh(_ generation: Int) -> Bool {
        generation == refreshGeneration
    }
}

// MARK: - Bookmarked

public struct StoriesBookmarkedDeckView: View {
    let onDiveDeeper: (Int) -> Void

    @State private var cards: [InsightCard] = []

    public init(onDiveDeeper: @escaping (Int) -> Void) {
        self.onDiveDeeper = onDiveDeeper
    }

    public var body: some View {
        Group {
            if cards.isEmpty {
                ContentUnavailableView(
                    "No bookmarks",
                    systemImage: "bookmark",
                    description: Text("Bookmark items from your Feed to keep them here.")
                )
            } else {
                ScrollView {
                    VStack(spacing: SharedAppTheme.spacingMedium) {
                        ForEach(cards) { card in
                            bookmarkedCard(card)
                        }
                    }
                    .padding(.horizontal, SharedAppTheme.spacingMedium)
                }
            }
        }
        .navigationTitle("Bookmarked")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .task {
            await load()
        }
    }

    private func bookmarkedCard(_ card: InsightCard) -> some View {
        VStack(alignment: .leading, spacing: SharedAppTheme.spacingMedium) {
            HStack {
                Text("#\(card.theme.tag)")
                    .font(SharedAppTheme.caption)
                    .foregroundStyle(SharedAppTheme.accent)
                Spacer()
                Button {
                    Task {
                        await StoriesFeedStore.shared.unbookmarkStory(storyId: card.id)
                        await load()
                    }
                } label: {
                    Image(systemName: "bookmark.slash")
                        .foregroundStyle(SharedAppTheme.accent)
                }
                .buttonStyle(.plain)
            }
            Text(card.subject)
                .font(SharedAppTheme.title3)
                .foregroundStyle(SharedAppTheme.primaryText)
            Text(card.summary)
                .font(SharedAppTheme.body)
                .foregroundStyle(SharedAppTheme.secondaryText)
            Button("Dive Deeper") {
                onDiveDeeper(card.emailId)
            }
            .buttonStyle(.borderedProminent)
            .tint(SharedAppTheme.accent)
        }
        .padding(SharedAppTheme.spacingMedium)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(SharedAppTheme.secondaryBackground)
        .cornerRadius(SharedAppTheme.cornerRadiusLarge)
    }

    private func load() async {
        let list = await StoriesFeedStore.shared.bookmarkedStories()
        await MainActor.run {
            cards = list
        }
    }
}
