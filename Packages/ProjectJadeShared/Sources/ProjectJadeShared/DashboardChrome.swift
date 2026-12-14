//
//  DashboardChrome.swift
//  ProjectJadeShared
//
//  Dashboard building blocks shared by the iOS and Mac apps. Every colour comes from the
//  active `AppThemePalette` in the environment, so Gold, Ocean, Forest, Violet and custom
//  palettes all restyle the Dashboard without any hardcoded values.
//

import SwiftUI

// MARK: - Palette roles

public extension AppThemePalette {
    /// Text and icons drawn on an accent fill.
    var dashboardOnAccent: Color { primaryBackground }
    /// 1pt card border.
    var dashboardCardBorder: Color { elevatedSurface }
    /// Hairline divider between rows inside a card.
    var dashboardDivider: Color { primaryText.opacity(0.08) }
    /// Chips, icon buttons and secondary buttons.
    var dashboardChip: Color { elevatedSurface }
    /// Avatars and neutral badges.
    var dashboardAvatar: Color { cardBackground }
    /// Muted caption text.
    var dashboardTertiaryText: Color { secondaryText.opacity(0.6) }
}

public enum DashboardMetrics {
    public static let cardCornerRadius: CGFloat = 16
    public static let storyCornerRadius: CGFloat = 14
    public static let cardPadding: CGFloat = 16
}

// MARK: - Card surface

private struct DashboardCardSurface: ViewModifier {
    @Environment(\.appThemePalette) private var palette
    let padding: CGFloat
    let cornerRadius: CGFloat

    func body(content: Content) -> some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(palette.secondaryBackground)
            )
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(palette.dashboardCardBorder, lineWidth: 1)
            )
    }
}

public extension View {
    /// Card chrome: secondary background, 1pt border, 16pt corners.
    func dashboardCard(
        padding: CGFloat = DashboardMetrics.cardPadding,
        cornerRadius: CGFloat = DashboardMetrics.cardCornerRadius
    ) -> some View {
        modifier(DashboardCardSurface(padding: padding, cornerRadius: cornerRadius))
    }
}

// MARK: - Section title

/// 13pt bold uppercase title with optional accent icon and count badge.
public struct DashboardSectionTitle<Trailing: View>: View {
    @Environment(\.appThemePalette) private var palette
    let title: String
    let systemImage: String?
    let count: Int?
    let trailing: Trailing

    public init(
        _ title: String,
        systemImage: String? = nil,
        count: Int? = nil,
        @ViewBuilder trailing: () -> Trailing
    ) {
        self.title = title
        self.systemImage = systemImage
        self.count = count
        self.trailing = trailing()
    }

    public var body: some View {
        HStack(spacing: 8) {
            if let systemImage {
                Image(systemName: systemImage)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(palette.accent)
            }
            Text(title.uppercased())
                .font(.system(size: 13, weight: .bold))
                .tracking(1)
                .foregroundStyle(palette.secondaryText)
                .lineLimit(1)
            if let count, count > 0 {
                DashboardCountBadge(count: count)
            }
            Spacer(minLength: 8)
            trailing
        }
    }
}

public extension DashboardSectionTitle where Trailing == EmptyView {
    init(_ title: String, systemImage: String? = nil, count: Int? = nil) {
        self.init(title, systemImage: systemImage, count: count) { EmptyView() }
    }
}

// MARK: - Badges and pills

/// Small count badge. Accent fill by default, neutral when `prominent` is false.
public struct DashboardCountBadge: View {
    @Environment(\.appThemePalette) private var palette
    let count: Int
    let prominent: Bool

    public init(count: Int, prominent: Bool = true) {
        self.count = count
        self.prominent = prominent
    }

    public var body: some View {
        Text(count > 999 ? "999+" : "\(count)")
            .font(.system(size: 11, weight: .bold))
            .monospacedDigit()
            .foregroundStyle(prominent ? palette.dashboardOnAccent : palette.primaryText)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(Capsule().fill(prominent ? palette.accent : palette.dashboardAvatar))
    }
}

/// Unread count pill for inbox rows: accent when it needs attention, neutral otherwise.
public struct DashboardUnreadPill: View {
    @Environment(\.appThemePalette) private var palette
    let count: Int
    let highlighted: Bool

    public init(count: Int, highlighted: Bool) {
        self.count = count
        self.highlighted = highlighted
    }

    public var body: some View {
        Text(count > 9999 ? "9999+" : "\(count)")
            .font(.system(size: 12, weight: .bold))
            .monospacedDigit()
            .foregroundStyle(highlighted ? palette.dashboardOnAccent : palette.primaryText)
            .padding(.horizontal, 9)
            .padding(.vertical, 3)
            .frame(minWidth: 30)
            .background(Capsule().fill(highlighted ? palette.accent : palette.dashboardAvatar))
    }
}

/// Neutral chip with a single line of text (e.g. a story's key fact).
public struct DashboardChip: View {
    @Environment(\.appThemePalette) private var palette
    let text: String
    let systemImage: String?

    public init(_ text: String, systemImage: String? = nil) {
        self.text = text
        self.systemImage = systemImage
    }

    public var body: some View {
        HStack(spacing: 4) {
            if let systemImage {
                Image(systemName: systemImage)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(palette.accent)
            }
            Text(text)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(palette.secondaryText)
                .lineLimit(1)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(Capsule().fill(palette.dashboardChip))
    }
}

/// Small accent dot used for unread and most-urgent markers.
public struct DashboardAccentDot: View {
    @Environment(\.appThemePalette) private var palette
    let visible: Bool
    let size: CGFloat

    public init(visible: Bool = true, size: CGFloat = 8) {
        self.visible = visible
        self.size = size
    }

    public var body: some View {
        Circle()
            .fill(visible ? palette.accent : Color.clear)
            .frame(width: size, height: size)
    }
}

// MARK: - Avatar

/// Monogram avatar on the palette's card background.
public struct DashboardMonogram: View {
    @Environment(\.appThemePalette) private var palette
    let name: String
    let size: CGFloat
    let accented: Bool

    public init(_ name: String, size: CGFloat = 32, accented: Bool = false) {
        self.name = name
        self.size = size
        self.accented = accented
    }

    private var initials: String {
        let cleaned = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let local = cleaned.contains("@") ? String(cleaned.split(separator: "@").first ?? "") : cleaned
        let words = local
            .split(whereSeparator: { $0 == " " || $0 == "." || $0 == "_" || $0 == "-" })
            .filter { !$0.isEmpty }
        let letters = words.prefix(2).compactMap(\.first).map { String($0).uppercased() }
        if letters.isEmpty { return "?" }
        return letters.joined()
    }

    public var body: some View {
        Text(initials)
            .font(.system(size: size * 0.38, weight: .bold))
            .foregroundStyle(accented ? palette.accent : palette.primaryText)
            .frame(width: size, height: size)
            .background(Circle().fill(palette.dashboardAvatar))
    }
}

// MARK: - Button labels

/// Filled accent button label, e.g. the header "Catch Up".
public struct DashboardPrimaryButtonLabel: View {
    @Environment(\.appThemePalette) private var palette
    let title: String
    let systemImage: String?
    let height: CGFloat

    public init(_ title: String, systemImage: String? = nil, height: CGFloat = 40) {
        self.title = title
        self.systemImage = systemImage
        self.height = height
    }

    public var body: some View {
        HStack(spacing: 6) {
            if let systemImage {
                Image(systemName: systemImage)
                    .font(.system(size: 14, weight: .bold))
            }
            Text(title)
                .font(.system(size: 15, weight: .semibold))
        }
        .foregroundStyle(palette.dashboardOnAccent)
        .padding(.horizontal, 18)
        .frame(height: height)
        .background(
            RoundedRectangle(cornerRadius: height / 2.6, style: .continuous)
                .fill(palette.accent)
        )
        .contentShape(Rectangle())
    }
}

/// Full-width secondary button label on the chip surface.
public struct DashboardWideButtonLabel: View {
    @Environment(\.appThemePalette) private var palette
    let title: String
    let systemImage: String

    public init(_ title: String, systemImage: String = "arrow.right") {
        self.title = title
        self.systemImage = systemImage
    }

    public var body: some View {
        HStack(spacing: 8) {
            Text(title)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(palette.primaryText)
            Image(systemName: systemImage)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(palette.accent)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 44)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(palette.dashboardChip)
        )
        .contentShape(Rectangle())
    }
}

/// Square icon button label on the chip surface.
public struct DashboardIconButtonLabel: View {
    @Environment(\.appThemePalette) private var palette
    let systemImage: String
    let size: CGFloat
    let tinted: Bool

    public init(_ systemImage: String, size: CGFloat = 30, tinted: Bool = false) {
        self.systemImage = systemImage
        self.size = size
        self.tinted = tinted
    }

    public var body: some View {
        Image(systemName: systemImage)
            .font(.system(size: size * 0.42, weight: .semibold))
            .foregroundStyle(tinted ? palette.accent : palette.secondaryText)
            .frame(width: size, height: size)
            .background(
                RoundedRectangle(cornerRadius: size * 0.3, style: .continuous)
                    .fill(palette.dashboardChip)
            )
            .contentShape(Rectangle())
    }
}

/// Accent text link with a chevron.
public struct DashboardLinkLabel: View {
    @Environment(\.appThemePalette) private var palette
    let title: String

    public init(_ title: String) {
        self.title = title
    }

    public var body: some View {
        HStack(spacing: 3) {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
            Image(systemName: "chevron.right")
                .font(.system(size: 10, weight: .semibold))
        }
        .foregroundStyle(palette.accent)
        .contentShape(Rectangle())
    }
}

/// Small trailing action label for a row ("Reply", "Open").
public struct DashboardRowActionLabel: View {
    @Environment(\.appThemePalette) private var palette
    let title: String
    let filled: Bool

    public init(_ title: String, filled: Bool = false) {
        self.title = title
        self.filled = filled
    }

    public var body: some View {
        Text(title)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(filled ? palette.dashboardOnAccent : palette.accent)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(
                Capsule().fill(filled ? palette.accent : palette.dashboardChip)
            )
    }
}

// MARK: - Segmented control

/// Compact segmented control drawn from palette tokens (system segmented pickers ignore the palette).
public struct DashboardSegmentedControl<Value: Hashable>: View {
    @Environment(\.appThemePalette) private var palette
    @Binding var selection: Value
    let options: [(value: Value, title: String)]
    let fontSize: CGFloat

    public init(selection: Binding<Value>, options: [(value: Value, title: String)], fontSize: CGFloat = 11) {
        self._selection = selection
        self.options = options
        self.fontSize = fontSize
    }

    public var body: some View {
        HStack(spacing: 2) {
            ForEach(options.indices, id: \.self) { index in
                let option = options[index]
                let isSelected = option.value == selection
                Button {
                    selection = option.value
                } label: {
                    Text(option.title)
                        .font(.system(size: fontSize, weight: .semibold))
                        .lineLimit(1)
                        .foregroundStyle(isSelected ? palette.primaryText : palette.dashboardTertiaryText)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(isSelected ? palette.dashboardAvatar : Color.clear)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(2)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(palette.dashboardChip)
        )
    }
}

/// Text tabs with an accent underline for the selected option.
public struct DashboardTabs<Value: Hashable>: View {
    @Environment(\.appThemePalette) private var palette
    @Binding var selection: Value
    let options: [(value: Value, title: String)]

    public init(selection: Binding<Value>, options: [(value: Value, title: String)]) {
        self._selection = selection
        self.options = options
    }

    public var body: some View {
        HStack(spacing: 14) {
            ForEach(options.indices, id: \.self) { index in
                let option = options[index]
                let isSelected = option.value == selection
                Button {
                    selection = option.value
                } label: {
                    VStack(spacing: 4) {
                        Text(option.title)
                            .font(.system(size: 12, weight: isSelected ? .semibold : .medium))
                            .foregroundStyle(isSelected ? palette.primaryText : palette.dashboardTertiaryText)
                        Capsule()
                            .fill(isSelected ? palette.accent : Color.clear)
                            .frame(height: 2)
                    }
                    .fixedSize()
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            Spacer(minLength: 0)
        }
    }
}

// MARK: - Story card

/// Feed story card body. The host wraps it in its own tap/navigation.
public struct DashboardStoryCard: View {
    @Environment(\.appThemePalette) private var palette
    let story: InsightCard
    let receivedAt: Date?
    let isUnread: Bool
    let isBookmarked: Bool
    let summaryLineLimit: Int
    let onToggleBookmark: (() -> Void)?
    let onMarkRead: (() -> Void)?
    let actionSize: CGFloat

    public init(
        story: InsightCard,
        receivedAt: Date?,
        isUnread: Bool,
        isBookmarked: Bool,
        summaryLineLimit: Int = 3,
        actionSize: CGFloat = 28,
        onToggleBookmark: (() -> Void)?,
        onMarkRead: (() -> Void)?
    ) {
        self.story = story
        self.receivedAt = receivedAt
        self.isUnread = isUnread
        self.isBookmarked = isBookmarked
        self.summaryLineLimit = summaryLineLimit
        self.actionSize = actionSize
        self.onToggleBookmark = onToggleBookmark
        self.onMarkRead = onMarkRead
    }

    private var senderDisplay: String {
        if let name = story.senderName, !name.isEmpty { return name }
        return story.sender
    }

    private var metaLine: String {
        guard let receivedAt else { return senderDisplay }
        return "\(senderDisplay) · \(DashboardFormatting.relative(receivedAt))"
    }

    private var keyFact: String? {
        story.keyPoints
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                DashboardMonogram(senderDisplay, size: 26, accented: true)
                Text(metaLine)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(palette.dashboardTertiaryText)
                    .lineLimit(1)
                Spacer(minLength: 4)
                DashboardAccentDot(visible: isUnread, size: 7)
            }

            Text(story.subject)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(palette.primaryText)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)

            if !story.summary.isEmpty {
                Text(story.summary)
                    .font(.system(size: 13))
                    .foregroundStyle(palette.secondaryText)
                    .lineLimit(summaryLineLimit)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 0)

            HStack(spacing: 6) {
                if let keyFact {
                    DashboardChip(keyFact, systemImage: "sparkle")
                        .layoutPriority(-1)
                }
                Spacer(minLength: 4)
                if let onToggleBookmark {
                    Button(action: onToggleBookmark) {
                        DashboardIconButtonLabel(
                            isBookmarked ? "bookmark.fill" : "bookmark",
                            size: actionSize,
                            tinted: isBookmarked
                        )
                    }
                    .buttonStyle(.plain)
                    .help(isBookmarked ? "Remove from Saved" : "Save")
                    .accessibilityLabel(isBookmarked ? "Remove from Saved" : "Save")
                }
                if let onMarkRead {
                    Button(action: onMarkRead) {
                        DashboardIconButtonLabel("checkmark", size: actionSize)
                    }
                    .buttonStyle(.plain)
                    .help("Mark as read")
                    .accessibilityLabel("Mark as read")
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: DashboardMetrics.storyCornerRadius, style: .continuous)
                .fill(palette.secondaryBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: DashboardMetrics.storyCornerRadius, style: .continuous)
                .strokeBorder(palette.dashboardCardBorder, lineWidth: 1)
        )
        .contentShape(RoundedRectangle(cornerRadius: DashboardMetrics.storyCornerRadius, style: .continuous))
    }
}

// MARK: - Brief rows

/// One brief item row: urgency dot, title, one-line subtitle, trailing action label.
public struct DashboardBriefItemRow: View {
    @Environment(\.appThemePalette) private var palette
    let item: DailyBriefingItem
    let isMostUrgent: Bool
    let actionTitle: String
    let filledAction: Bool

    public init(item: DailyBriefingItem, isMostUrgent: Bool, actionTitle: String, filledAction: Bool = false) {
        self.item = item
        self.isMostUrgent = isMostUrgent
        self.actionTitle = actionTitle
        self.filledAction = filledAction
    }

    private var subtitle: String {
        let sender = (item.senderName?.isEmpty == false ? item.senderName! : item.sender)
        if let summary = item.summary?.trimmingCharacters(in: .whitespacesAndNewlines), !summary.isEmpty {
            return "\(sender) · \(summary)"
        }
        let snippet = item.snippet.trimmingCharacters(in: .whitespacesAndNewlines)
        return snippet.isEmpty ? sender : "\(sender) · \(snippet)"
    }

    public var body: some View {
        HStack(alignment: .center, spacing: 10) {
            Circle()
                .fill(isMostUrgent ? palette.accent : palette.dashboardAvatar)
                .frame(width: 8, height: 8)

            VStack(alignment: .leading, spacing: 2) {
                Text(item.subject)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(palette.primaryText)
                    .lineLimit(1)
                Text(subtitle)
                    .font(.system(size: 12))
                    .foregroundStyle(palette.dashboardTertiaryText)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            DashboardRowActionLabel(actionTitle, filled: filledAction)
        }
        .padding(.vertical, 8)
        .contentShape(Rectangle())
    }
}

public extension BriefingSectionKind {
    /// Trailing action shown on a Dashboard brief row.
    var dashboardActionTitle: String {
        switch self {
        case .urgentToday: return "Reply"
        default: return "Open"
        }
    }
}

// MARK: - Formatting

public enum DashboardFormatting {
    public static func relative(_ date: Date, now: Date = Date()) -> String {
        let seconds = now.timeIntervalSince(date)
        if seconds < 60 { return "now" }
        if seconds < 3600 { return "\(Int(seconds / 60))m" }
        if seconds < 86_400 { return "\(Int(seconds / 3600))h" }
        if seconds < 7 * 86_400 { return "\(Int(seconds / 86_400))d" }
        return date.formatted(.dateTime.month(.abbreviated).day())
    }

    public static func timeOfDayGreeting(_ date: Date = Date()) -> String {
        switch Calendar.current.component(.hour, from: date) {
        case 0..<12: return "GOOD MORNING"
        case 12..<17: return "GOOD AFTERNOON"
        default: return "GOOD EVENING"
        }
    }

    /// "Sunday, December 13 · 42 unread across 3 inboxes · 7 saved"
    public static func summaryLine(unread: Int, inboxCount: Int, saved: Int, date: Date = Date()) -> String {
        var parts = [date.formatted(.dateTime.weekday(.wide).month(.wide).day())]
        if inboxCount > 0 {
            let inboxes = inboxCount == 1 ? "1 inbox" : "\(inboxCount) inboxes"
            parts.append("\(unread) unread across \(inboxes)")
        }
        parts.append("\(saved) saved")
        return parts.joined(separator: " · ")
    }

    public static func briefUpdated(_ date: Date) -> String {
        if Calendar.current.isDateInToday(date) {
            return "Updated \(date.formatted(date: .omitted, time: .shortened))"
        }
        return "Updated \(date.formatted(.dateTime.month(.abbreviated).day().hour().minute()))"
    }
}

// MARK: - Dashboard header

/// Greeting, name, summary line and the trailing primary action.
public struct DashboardHeader<Action: View>: View {
    @Environment(\.appThemePalette) private var palette
    let name: String
    let summary: String
    let nameSize: CGFloat
    let action: Action

    public init(name: String, summary: String, nameSize: CGFloat = 34, @ViewBuilder action: () -> Action) {
        self.name = name
        self.summary = summary
        self.nameSize = nameSize
        self.action = action()
    }

    public var body: some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(DashboardFormatting.timeOfDayGreeting())
                    .font(.system(size: 11, weight: .bold))
                    .tracking(1.2)
                    .foregroundStyle(palette.accent)
                Text(name)
                    .font(.system(size: nameSize, weight: .bold))
                    .foregroundStyle(palette.primaryText)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Text(summary)
                    .font(.system(size: 13))
                    .foregroundStyle(palette.secondaryText)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            action
        }
    }
}

// MARK: - Progress and skeletons

/// Small spinner with a caption, e.g. "Generating brief…".
public struct DashboardBusyLabel: View {
    @Environment(\.appThemePalette) private var palette
    let title: String

    public init(_ title: String) {
        self.title = title
    }

    public var body: some View {
        HStack(spacing: 6) {
            ProgressView()
                .controlSize(.small)
                .tint(palette.accent)
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(palette.secondaryText)
                .lineLimit(1)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Gently pulsing placeholder block on the chip surface.
public struct DashboardSkeletonBlock: View {
    @Environment(\.appThemePalette) private var palette
    @State private var dimmed = false
    let width: CGFloat?
    let height: CGFloat

    public init(width: CGFloat? = nil, height: CGFloat = 12) {
        self.width = width
        self.height = height
    }

    public var body: some View {
        RoundedRectangle(cornerRadius: height / 2, style: .continuous)
            .fill(palette.dashboardChip)
            .frame(width: width, height: height)
            .frame(maxWidth: width == nil ? .infinity : nil, alignment: .leading)
            .opacity(dimmed ? 0.45 : 1)
            .onAppear {
                withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) {
                    dimmed = true
                }
            }
            .accessibilityHidden(true)
    }
}

/// Placeholder lines for a brief that's being written.
public struct DashboardSkeletonParagraph: View {
    let lines: Int
    let lineHeight: CGFloat

    public init(lines: Int = 3, lineHeight: CGFloat = 14) {
        self.lines = lines
        self.lineHeight = lineHeight
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(0..<lines, id: \.self) { index in
                if index == lines - 1 {
                    DashboardSkeletonBlock(width: 180, height: lineHeight)
                } else {
                    DashboardSkeletonBlock(height: lineHeight)
                }
            }
        }
    }
}

/// Placeholder Feed story card.
public struct DashboardStorySkeletonCard: View {
    @Environment(\.appThemePalette) private var palette

    public init() {}

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                DashboardSkeletonBlock(width: 26, height: 26)
                DashboardSkeletonBlock(width: 120, height: 10)
            }
            DashboardSkeletonBlock(height: 14)
            DashboardSkeletonBlock(width: 200, height: 14)
            DashboardSkeletonBlock(height: 10)
            DashboardSkeletonBlock(width: 160, height: 10)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: DashboardMetrics.storyCornerRadius, style: .continuous)
                .fill(palette.secondaryBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: DashboardMetrics.storyCornerRadius, style: .continuous)
                .strokeBorder(palette.dashboardCardBorder, lineWidth: 1)
        )
        .accessibilityLabel("Loading story")
    }
}
