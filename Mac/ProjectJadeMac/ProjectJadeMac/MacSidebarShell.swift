//
//  MacSidebarShell.swift
//  ProjectJadeMac
//
//  Shared sidebar chrome: scrollable `List` + pinned **Refresh** + **Settings** (matches Mail row styling).
//

import SwiftUI
import ProjectJadeShared

/// One row in the sidebar **Shortcuts** panel (keyboard hints for the current screen).
struct MacSidebarContextualShortcut: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    /// Human-readable shortcut, e.g. `E`, `⌘R`, `⌘⇧U`.
    let shortcutDisplay: String

    init(title: String, shortcutDisplay: String) {
        self.title = title
        self.shortcutDisplay = shortcutDisplay
        self.id = "\(title)-\(shortcutDisplay)"
    }
}

/// Feature-specific shortcuts shown **above** the global block in the sidebar (e.g. Catch Up).
struct MacSidebarFeatureShortcutSection: Equatable, Sendable {
    let title: String
    let shortcuts: [MacSidebarContextualShortcut]
}


/// Leading icon for `MacSidebarListRowButton`: SF Symbol or catalog image.
enum MacSidebarListRowIcon: Equatable, Sendable {
    case system(String)
    case asset(String)
}

/// Leading label + optional inset, shared by sidebar rows and custom category rows with menus.
struct MacSidebarRowLeadingContent: View {
    var leadingInset: CGFloat = 0
    let title: String
    let icon: MacSidebarListRowIcon

    var body: some View {
        HStack(spacing: 8) {
            if leadingInset > 0 {
                Color.clear.frame(width: leadingInset)
            }
            switch icon {
            case .system(let name):
                Label(title, systemImage: name)
                    .frame(maxWidth: .infinity, alignment: .leading)
            case .asset(let name):
                HStack(spacing: 8) {
                    Image(name)
                        .renderingMode(.original)
                        .resizable()
                        .interpolation(.high)
                        .scaledToFit()
                        .frame(width: 17, height: 17)
                    Text(title)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }
}

// MARK: - Refresh state

/// Snapshot of per-domain refresh state passed into `MacSidebarShell` to power the refresh widget.
struct MacSidebarRefreshState: Equatable {
    var isRefreshingMail: Bool = false
    var lastMailRefreshAt: Date? = nil

    var isAnyRefreshing: Bool { isRefreshingMail }
}

// MARK: - Section header

/// Standard sidebar section title (Mail-style: small, semibold, secondary) with optional trailing control.
struct MacSidebarSectionHeader<Trailing: View>: View {
    let title: String
    @ViewBuilder var trailing: () -> Trailing

    init(title: String, @ViewBuilder trailing: @escaping () -> Trailing) {
        self.title = title
        self.trailing = trailing
    }

    var body: some View {
        HStack(spacing: 4) {
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(MacAppTheme.secondaryText.opacity(0.8))
            Spacer(minLength: 4)
            trailing()
        }
        .padding(.top, 6)
    }
}

extension MacSidebarSectionHeader where Trailing == EmptyView {
    init(title: String) {
        self.init(title: title) { EmptyView() }
    }
}

// MARK: - Footer (refresh status + Settings)

/// One row in the sidebar's refresh status panel: what it is, when it last refreshed, and a refresh trigger.
struct MacSidebarStatusItem: Identifiable {
    let id: String
    let title: String
    let systemImage: String
    let lastRefreshed: Date?
    let isRefreshing: Bool
    let refreshHelp: String
    let onRefresh: () -> Void
}

private struct MacSidebarFooter: View {
    let items: [MacSidebarStatusItem]
    let onOpenSettings: () -> Void

    @State private var animPhase: CGFloat = 0

    private var anyRefreshing: Bool { items.contains { $0.isRefreshing } }

    var body: some View {
        VStack(spacing: 0) {
            if anyRefreshing {
                indeterminateBar
            } else {
                Divider().opacity(0.35)
            }
            TimelineView(.periodic(from: .now, by: 30)) { timeline in
                VStack(spacing: 0) {
                    ForEach(items) { item in
                        statusRow(item, now: timeline.date)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
            }
            Divider().opacity(0.2)
            Button(action: onOpenSettings) {
                Label("Settings", systemImage: "gearshape")
                    .labelStyle(.titleAndIcon)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(MacAppTheme.primaryText)
            .help("Settings (⌘,)")
        }
        .background(MacAppTheme.secondaryBackground.opacity(0.55))
    }

    private func statusRow(_ item: MacSidebarStatusItem, now: Date) -> some View {
        HStack(spacing: 7) {
            Image(systemName: item.systemImage)
                .font(.system(size: 10.5))
                .foregroundStyle(MacAppTheme.secondaryText.opacity(0.6))
                .frame(width: 14, alignment: .center)
            Text(item.title)
                .font(.system(size: 11.5))
                .foregroundStyle(MacAppTheme.primaryText)
            Spacer(minLength: 4)
            Text(item.isRefreshing ? "Refreshing…" : FeatureRefreshCenter.shortRelative(item.lastRefreshed, now: now))
                .font(.system(size: 10.5))
                .monospacedDigit()
                .foregroundStyle(item.isRefreshing ? MacAppTheme.accent : MacAppTheme.secondaryText.opacity(0.55))
            if item.isRefreshing {
                ProgressView()
                    .controlSize(.mini)
                    .frame(width: 18, height: 18)
                    .help("\(item.title) is refreshing")
            } else {
                Button(action: item.onRefresh) {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 10.5, weight: .medium))
                        .frame(width: 18, height: 18)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(MacAppTheme.secondaryText)
                .help(item.refreshHelp)
            }
        }
        .padding(.vertical, 2)
    }

    private var indeterminateBar: some View {
        GeometryReader { geo in
            let trackW = geo.size.width
            let segW = trackW * 0.42
            let x = animPhase * (trackW + segW) - segW

            ZStack(alignment: .leading) {
                Rectangle()
                    .fill(MacAppTheme.accent.opacity(0.12))
                    .frame(maxWidth: .infinity)
                Rectangle()
                    .fill(
                        LinearGradient(
                            colors: [
                                MacAppTheme.accent.opacity(0.15),
                                MacAppTheme.accent.opacity(0.85),
                                MacAppTheme.accent.opacity(0.15)
                            ],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
                    .frame(width: segW)
                    .offset(x: max(0, x))
            }
            .clipped()
        }
        .frame(height: 2)
        .onAppear {
            animPhase = 0
            withAnimation(.linear(duration: 1.5).repeatForever(autoreverses: false)) {
                animPhase = 1
            }
        }
        .onDisappear {
            animPhase = 0
        }
    }
}

// MARK: - Shell

/// Primary-tab sidebar: scrollable sections plus optional **pinned** accessory (e.g. mini calendar), then Refresh widget + Settings.
struct MacSidebarShell<Content: View>: View {
    @EnvironmentObject private var sidebarShortcutsStore: MacSidebarShortcutsStore

    var minColumnWidth: CGFloat = 220
    var idealColumnWidth: CGFloat = 240
    var maxColumnWidth: CGFloat = 280
    /// Static feature shortcuts when not using the shared store.
    var featureShortcutSection: MacSidebarFeatureShortcutSection? = nil
    /// App-wide shortcuts (navigation, refresh, next tab). Shown **below** feature shortcuts.
    var globalShortcuts: [MacSidebarContextualShortcut] = MacSidebarShortcutLibrary.global
    var onRefresh: () -> Void
    var onOpenSettings: () -> Void
    /// Per-domain refresh timestamps and loading flags — drives the Mail row in the footer.
    var refreshState: MacSidebarRefreshState = .init()
    /// Extra status rows under Mail (Catch Up, Stories, Brief).
    var featureStatusItems: [MacSidebarStatusItem] = []
    /// Pinned between the scrolling list and the Refresh/Settings footer (e.g. mini month).
    var bottomAccessory: (() -> AnyView)?
    @ViewBuilder var content: () -> Content

    @AppStorage("MacSidebarShortcutsPanelExpanded") private var shortcutsSectionExpanded = false

    private var featureSectionsToShow: [MacSidebarFeatureShortcutSection] {
        let dynamic = sidebarShortcutsStore.orderedFeatureSections
        if !dynamic.isEmpty { return dynamic }
        if let featureShortcutSection, !featureShortcutSection.shortcuts.isEmpty {
            return [featureShortcutSection]
        }
        return []
    }

    init(
        minColumnWidth: CGFloat = 220,
        idealColumnWidth: CGFloat = 240,
        maxColumnWidth: CGFloat = 280,
        featureShortcutSection: MacSidebarFeatureShortcutSection? = nil,
        globalShortcuts: [MacSidebarContextualShortcut] = MacSidebarShortcutLibrary.global,
        onRefresh: @escaping () -> Void,
        onOpenSettings: @escaping () -> Void,
        refreshState: MacSidebarRefreshState = .init(),
        featureStatusItems: [MacSidebarStatusItem] = [],
        bottomAccessory: (() -> AnyView)? = nil,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.minColumnWidth = minColumnWidth
        self.idealColumnWidth = idealColumnWidth
        self.maxColumnWidth = maxColumnWidth
        self.featureShortcutSection = featureShortcutSection
        self.globalShortcuts = globalShortcuts
        self.onRefresh = onRefresh
        self.onOpenSettings = onOpenSettings
        self.refreshState = refreshState
        self.featureStatusItems = featureStatusItems
        self.bottomAccessory = bottomAccessory
        self.content = content
    }

    var body: some View {
        VStack(spacing: 0) {
            List {
                content()
            }
            .listStyle(.sidebar)
            .scrollContentBackground(.hidden)
            .background(MacAppTheme.primaryBackground)

            if let bottomAccessory {
                bottomAccessory()
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(MacAppTheme.primaryBackground)
            }

            if !globalShortcuts.isEmpty || !featureSectionsToShow.isEmpty {
                Divider()
                    .opacity(0.25)
                MacSidebarShortcutsPanel(
                    featureSections: featureSectionsToShow,
                    globalShortcuts: globalShortcuts,
                    isExpanded: $shortcutsSectionExpanded
                )
            }

            MacSidebarFooter(
                items: [mailStatusItem] + featureStatusItems,
                onOpenSettings: onOpenSettings
            )
        }
        .navigationSplitViewColumnWidth(min: minColumnWidth, ideal: idealColumnWidth, max: maxColumnWidth)
    }

    private var mailStatusItem: MacSidebarStatusItem {
        MacSidebarStatusItem(
            id: "mail",
            title: "Mail",
            systemImage: "envelope",
            lastRefreshed: refreshState.lastMailRefreshAt,
            isRefreshing: refreshState.isRefreshingMail,
            refreshHelp: "Sync mail (⌘R)",
            onRefresh: onRefresh
        )
    }
}

private struct MacSidebarShortcutsPanel: View {
    let featureSections: [MacSidebarFeatureShortcutSection]
    let globalShortcuts: [MacSidebarContextualShortcut]
    @Binding var isExpanded: Bool

    private var showsFeatureBlock: Bool {
        featureSections.contains { !$0.shortcuts.isEmpty }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(.easeInOut(duration: 0.2)) {
                    isExpanded.toggle()
                }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "keyboard")
                        .font(.system(size: 10))
                    Text("Keyboard Shortcuts")
                        .font(.system(size: 11, weight: .medium))
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                }
                .foregroundStyle(MacAppTheme.secondaryText.opacity(0.7))
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isExpanded {
                ForEach(Array(featureSections.enumerated()), id: \.offset) { index, section in
                    if !section.shortcuts.isEmpty {
                        subsectionTitle(section.title)
                            .padding(.top, index == 0 ? 4 : 10)
                        ForEach(section.shortcuts) { item in
                            shortcutRow(item)
                        }
                    }
                }

                subsectionTitle("Global")
                    .padding(.top, showsFeatureBlock ? 10 : 4)
                ForEach(globalShortcuts) { item in
                    shortcutRow(item)
                }
                Color.clear.frame(height: 6)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(MacAppTheme.primaryBackground)
    }

    private func subsectionTitle(_ text: String) -> some View {
        Text(text.uppercased())
            .font(.system(size: 9.5, weight: .semibold))
            .tracking(0.6)
            .foregroundStyle(MacAppTheme.secondaryText.opacity(0.55))
            .padding(.horizontal, 12)
            .padding(.bottom, 3)
    }

    private func shortcutRow(_ item: MacSidebarContextualShortcut) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(item.title)
                .font(.system(size: 11))
                .foregroundStyle(MacAppTheme.secondaryText.opacity(0.85))
                .lineLimit(1)
            Spacer(minLength: 8)
            Text(item.shortcutDisplay)
                .font(.system(size: 10, weight: .medium, design: .monospaced))
                .foregroundStyle(MacAppTheme.secondaryText.opacity(0.5))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 2.5)
    }
}

/// A Mail-style selectable row inside a sidebar `List` (accent when selected, neutral selection background).
struct MacSidebarListRowButton: View {
    var leadingInset: CGFloat = 0
    /// When `false`, selected row uses primary text + semibold instead of accent (quieter Calendar Tools strip).
    var accentWhenSelected: Bool = true
    let title: String
    let icon: MacSidebarListRowIcon
    let isSelected: Bool
    /// Optional count badge shown on the trailing edge (hidden when nil or 0).
    var badge: Int? = nil
    /// Optional inline shortcut badge shown beside the row label.
    var shortcutHint: String? = nil
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                inlineLeadingContent
                if let shortcutHint {
                    MacKeycapBadge(text: shortcutHint)
                        .padding(.leading, 2)
                }
                Spacer(minLength: 4)
                if let count = badge, count > 0 {
                    Text("\(count)")
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                        .foregroundStyle(isSelected ? MacAppTheme.accent : MacAppTheme.secondaryText)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(
                            Capsule()
                                .fill(isSelected
                                      ? MacAppTheme.accent.opacity(0.15)
                                      : MacAppTheme.secondaryText.opacity(0.12))
                        )
                }
            }
        }
        .buttonStyle(.plain)
        .foregroundStyle(foregroundForSelection)
        .fontWeight(fontWeightForSelection)
        .listRowBackground(isSelected ? MacAppTheme.sidebarSelectionBackground : Color.clear)
    }

    private var foregroundForSelection: Color {
        if isSelected {
            return accentWhenSelected ? MacAppTheme.accent : MacAppTheme.primaryText
        }
        return MacAppTheme.primaryText
    }

    private var fontWeightForSelection: Font.Weight {
        if isSelected && !accentWhenSelected { return .semibold }
        return .regular
    }

    @ViewBuilder
    private var inlineLeadingContent: some View {
        HStack(spacing: 8) {
            if leadingInset > 0 {
                Color.clear.frame(width: leadingInset)
            }
            switch icon {
            case .system(let name):
                Image(systemName: name)
                    .frame(width: 17, alignment: .center)
                Text(title)
                    .lineLimit(1)
            case .asset(let name):
                Image(name)
                    .renderingMode(.original)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .frame(width: 17, height: 17)
                Text(title)
                    .lineLimit(1)
            }
        }
    }
}
