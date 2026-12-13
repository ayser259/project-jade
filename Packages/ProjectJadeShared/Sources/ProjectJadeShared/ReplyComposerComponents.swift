//
//  ReplyComposerComponents.swift
//  ProjectJadeShared
//
//  Pieces of the reply composer. Layout lives in EmailReplyComposerCoreView.
//

import SwiftUI

// MARK: - Recipient tokens

/// A To / Cc / Bcc row: each address is a chip (tap × to remove), and typing adds more.
/// The model keeps the header-string form (`"Name" <a@b.com>, c@d.com`).
struct ReplyRecipientTokenField: View {
    let label: String
    @Binding var text: String
    var isDisabled: Bool
    var trailing: AnyView? = nil

    @State private var entry = ""
    @FocusState private var entryFocused: Bool

    private var addresses: [ReplyMailboxAddress] {
        ReplyRecipientResolver.parseAddresses(from: text)
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(label)
                .font(.subheadline)
                .foregroundStyle(SharedAppTheme.secondaryText)
                .frame(minWidth: 30, alignment: .leading)
            ReplyFlowLayout(spacing: 6, lineSpacing: 6) {
                ForEach(addresses) { address in
                    chip(address)
                }
                TextField(addresses.isEmpty ? "Add recipient" : "", text: $entry)
                    .textFieldStyle(.plain)
                    .font(.subheadline)
                    .foregroundStyle(SharedAppTheme.primaryText)
                    #if os(iOS)
                    .keyboardType(.emailAddress)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    #endif
                    .focused($entryFocused)
                    .frame(minWidth: 80)
                    .onSubmit(commitEntry)
                    .onChange(of: entry) { _, value in
                        if value.contains(",") || value.contains(";") { commitEntry() }
                    }
                    .onChange(of: entryFocused) { _, focused in
                        if !focused { commitEntry() }
                    }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let trailing { trailing }
        }
        .padding(.vertical, 9)
        .disabled(isDisabled)
    }

    private func chip(_ address: ReplyMailboxAddress) -> some View {
        HStack(spacing: 4) {
            Text(address.displayName ?? address.email)
                .font(.subheadline)
                .lineLimit(1)
                .foregroundStyle(SharedAppTheme.primaryText)
            Button {
                remove(address)
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(SharedAppTheme.secondaryText)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Remove \(address.email)")
        }
        .padding(.leading, 10)
        .padding(.trailing, 8)
        .padding(.vertical, 4)
        .background(Capsule().fill(SharedAppTheme.accent.opacity(0.14)))
        .overlay(Capsule().strokeBorder(SharedAppTheme.accent.opacity(0.25), lineWidth: 0.5))
        .help(address.email)
    }

    private func commitEntry() {
        let raw = entry.trimmingCharacters(in: CharacterSet(charactersIn: " ,;\n"))
        entry = ""
        guard !raw.isEmpty else { return }
        let added = ReplyRecipientResolver.parseAddresses(from: raw)
        guard !added.isEmpty else { return }
        var merged = addresses
        for address in added where !merged.contains(where: { $0.id == address.id }) {
            merged.append(address)
        }
        text = ReplyRecipientResolver.formattedHeaderList(merged)
    }

    private func remove(_ address: ReplyMailboxAddress) {
        text = ReplyRecipientResolver.formattedHeaderList(addresses.filter { $0.id != address.id })
    }
}

/// Wraps chips onto new lines.
struct ReplyFlowLayout: Layout {
    var spacing: CGFloat = 6
    var lineSpacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 400
        var x: CGFloat = 0, y: CGFloat = 0, lineHeight: CGFloat = 0
        for (index, view) in subviews.enumerated() {
            var size = view.sizeThatFits(ProposedViewSize(width: width, height: nil))
            if index == subviews.count - 1 { size.width = min(size.width, 80) }
            if x > 0, x + size.width > width {
                x = 0
                y += lineHeight + lineSpacing
                lineHeight = 0
            }
            x += size.width + spacing
            lineHeight = max(lineHeight, size.height)
        }
        return CGSize(width: width, height: y + lineHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, lineHeight: CGFloat = 0
        for (index, view) in subviews.enumerated() {
            var size = view.sizeThatFits(ProposedViewSize(width: bounds.width, height: nil))
            if index == subviews.count - 1 { size.width = min(size.width, 80) }
            if x > bounds.minX, x + size.width > bounds.maxX {
                x = bounds.minX
                y += lineHeight + lineSpacing
                lineHeight = 0
            }
            // The text field (last) takes the rest of the line.
            if index == subviews.count - 1 {
                size.width = max(size.width, bounds.maxX - x)
            }
            view.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(width: size.width, height: size.height))
            x += size.width + spacing
            lineHeight = max(lineHeight, size.height)
        }
    }
}

// MARK: - Quoted original

/// Collapsed "•••" like Mail; expands to the original message with a quote bar.
struct ReplyQuotedOriginal: View {
    let preview: String
    @Binding var isExpanded: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                withAnimation(.snappy) { isExpanded.toggle() }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 12, weight: .bold))
                    Text(isExpanded ? "Hide original" : "Show original")
                        .font(.caption.weight(.medium))
                }
                .foregroundStyle(SharedAppTheme.secondaryText)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Capsule().fill(SharedAppTheme.secondaryBackground.opacity(0.8)))
            }
            .buttonStyle(.plain)
            .help(isExpanded ? "Hide the original message (it won't be quoted)" : "Show and quote the original message")

            if isExpanded {
                HStack(alignment: .top, spacing: 10) {
                    RoundedRectangle(cornerRadius: 1.5)
                        .fill(SharedAppTheme.accent.opacity(0.5))
                        .frame(width: 3)
                    Text(preview)
                        .font(.callout)
                        .foregroundStyle(SharedAppTheme.secondaryText)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
    }
}

// MARK: - AI bar

/// Everything AI in one place, above the keyboard / at the bottom of the panel:
/// suggested replies (tap to fill), intent chips (Yes, No, Thanks, Schedule, More info),
/// rewrite chips once there's text (Shorten, Soften, Direct), and Ask AI for anything else.
/// On-device suggestions load on their own; cloud generation only runs on a tap.
struct ReplyAIBar: View {
    @Bindable var model: ReplyDraftViewModel
    var askFocus: FocusState<Bool>.Binding

    private var hasBody: Bool {
        !model.bodyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if model.isQuickReplyVisible || model.hasQuickReplyDraft || model.isGeneratingQuickReply {
                askPanel
                    .padding(.horizontal, 12)
                    .padding(.top, 10)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            if let error = model.quickReplyError {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .padding(.horizontal, 16)
                    .padding(.top, 6)
            }
            chipRow
        }
        .background(.bar)
        .animation(.snappy, value: model.isQuickReplyVisible)
        .animation(.snappy, value: model.hasQuickReplyDraft)
    }

    // MARK: Chips

    private var chipRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                if model.isQuickReplyAvailable {
                    aiToggleChip
                }

                // Suggested replies: full sentences, tap to put in the body.
                if model.isLoadingSmartReplies {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.mini)
                        Text("Suggesting…")
                    }
                    .font(.caption)
                    .foregroundStyle(SharedAppTheme.secondaryText)
                    .padding(.horizontal, 6)
                } else if !model.smartReplies.isEmpty {
                    ForEach(model.smartReplies) { option in
                        chip(option.label, systemImage: "text.bubble", style: .suggestion) {
                            model.applySmartReply(option)
                        }
                        .help(option.reply)
                        .accessibilityHint(option.reply)
                    }
                } else if model.canRequestSmartReplies {
                    chip("Suggest replies", systemImage: "text.bubble", style: .plain) {
                        Task { await model.loadSmartReplies(userRequested: true) }
                    }
                }

                if model.isQuickReplyAvailable {
                    divider
                    if hasBody {
                        ForEach([QuickReplyAction.shorten, .soften, .makeDirect]) { action in
                            chip(action.title, systemImage: action.systemImage, style: .plain) {
                                Task { await model.generateQuickReply(action: action) }
                            }
                        }
                    } else {
                        ForEach([QuickReplyAction.yes, .no, .thanks, .schedule, .needMoreInfo]) { action in
                            chip(action.title, systemImage: action.systemImage, style: .plain) {
                                Task { await model.generateQuickReply(action: action) }
                            }
                        }
                    }
                } else if let message = model.quickReplyAvailabilityMessage {
                    Text("AI drafting is off. \(message)")
                        .font(.caption)
                        .foregroundStyle(SharedAppTheme.secondaryText)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
        }
        .disabled(model.isSending || model.sendCountdown != nil)
    }

    private var aiToggleChip: some View {
        Button {
            withAnimation(.snappy) { model.toggleQuickReplyVisibility() }
            if model.isQuickReplyVisible { askFocus.wrappedValue = true }
        } label: {
            Label("Ask AI", systemImage: "sparkles")
                .font(.caption.weight(.semibold))
                .foregroundStyle(model.isQuickReplyVisible ? Color.black : SharedAppTheme.accent)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(Capsule().fill(model.isQuickReplyVisible ? SharedAppTheme.accent : SharedAppTheme.accent.opacity(0.15)))
        }
        .buttonStyle(.plain)
        #if os(macOS)
        .help("Write or revise with AI  [⌥Q]")
        #endif
    }

    private var divider: some View {
        Rectangle()
            .fill(SharedAppTheme.secondaryText.opacity(0.25))
            .frame(width: 1, height: 18)
    }

    private enum ChipStyle { case suggestion, plain }

    private func chip(_ title: String, systemImage: String, style: ChipStyle, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .font(.caption.weight(.medium))
                .foregroundStyle(style == .suggestion ? SharedAppTheme.primaryText : SharedAppTheme.secondaryText)
                .padding(.horizontal, 11)
                .padding(.vertical, 7)
                .background(Capsule().fill(SharedAppTheme.secondaryBackground.opacity(style == .suggestion ? 1 : 0.7)))
                .overlay(Capsule().strokeBorder(SharedAppTheme.secondaryText.opacity(0.15), lineWidth: 0.5))
        }
        .buttonStyle(.plain)
        .disabled(model.isGeneratingQuickReply)
    }

    // MARK: Ask panel

    private var askPanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            if model.isGeneratingQuickReply {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(model.hasQuickReplyDraft ? "Revising…" : "Writing…")
                        .font(.subheadline)
                        .foregroundStyle(SharedAppTheme.secondaryText)
                }
            } else if model.hasQuickReplyDraft {
                VStack(alignment: .leading, spacing: 6) {
                    Label("AI draft", systemImage: "sparkles")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(SharedAppTheme.accent)
                    ScrollView {
                        TextField("", text: $model.quickReplyDraft, axis: .vertical)
                            .textFieldStyle(.plain)
                            .font(.callout)
                            .foregroundStyle(SharedAppTheme.primaryText)
                    }
                    .frame(maxHeight: 160)
                    HStack(spacing: 8) {
                        Button {
                            withAnimation(.snappy) { hasBody ? model.replaceWithQuickReply() : model.insertQuickReply() }
                        } label: {
                            Text(hasBody ? "Replace" : "Use draft").fontWeight(.semibold)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(SharedAppTheme.accent)
                        .foregroundStyle(.black)
                        #if os(macOS)
                        .help("Use this draft  [⌥I]")
                        #endif
                        if hasBody {
                            Button("Add below") { withAnimation(.snappy) { model.insertQuickReply() } }
                                .buttonStyle(.bordered)
                        }
                        Spacer()
                        Button("Discard", role: .destructive) { withAnimation(.snappy) { model.discardQuickReply() } }
                            .buttonStyle(.borderless)
                    }
                    .controlSize(.small)
                }
            }

            HStack(alignment: .bottom, spacing: 8) {
                TextField(
                    model.hasQuickReplyDraft ? "Tell AI what to change…" : "Tell AI what to say…",
                    text: $model.quickReplyAsk,
                    axis: .vertical
                )
                .textFieldStyle(.plain)
                .font(.callout)
                .lineLimit(1...4)
                .focused(askFocus)
                .onSubmit { generate() }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(SharedAppTheme.primaryBackground.opacity(0.8)))
                .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(SharedAppTheme.secondaryText.opacity(0.2), lineWidth: 0.5))

                Button(action: generate) {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.system(size: 28))
                        .foregroundStyle(canGenerate ? SharedAppTheme.accent : SharedAppTheme.secondaryText.opacity(0.4))
                }
                .buttonStyle(.plain)
                .disabled(!canGenerate)
                #if os(macOS)
                .help(model.hasQuickReplyDraft ? "Update the draft  [⌥U]" : "Generate  [⌥G]")
                #endif
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: SharedAppTheme.cornerRadiusMedium, style: .continuous)
                .fill(SharedAppTheme.secondaryBackground)
        )
    }

    private var canGenerate: Bool {
        !model.isGeneratingQuickReply && !model.quickReplyAsk.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func generate() {
        guard canGenerate else { return }
        Task {
            await model.generateQuickReply(action: .custom)
            model.quickReplyAsk = ""
        }
    }
}

// MARK: - Undo send

struct ReplyUndoSendBanner: View {
    @Bindable var model: ReplyDraftViewModel

    var body: some View {
        if let seconds = model.sendCountdown {
            HStack(spacing: 12) {
                ProgressView(value: Double(ReplyDraftViewModel.undoSendSeconds - seconds + 1), total: Double(ReplyDraftViewModel.undoSendSeconds))
                    .progressViewStyle(.circular)
                    .controlSize(.small)
                    .tint(SharedAppTheme.accent)
                Text("Sending in \(seconds)s")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(SharedAppTheme.primaryText)
                    .monospacedDigit()
                Spacer()
                Button("Send now") { model.sendNow() }
                    .buttonStyle(.borderless)
                    .foregroundStyle(SharedAppTheme.secondaryText)
                Button("Undo") { withAnimation(.snappy) { model.undoSend() } }
                    .font(.subheadline.weight(.semibold))
                    .buttonStyle(.borderless)
                    .foregroundStyle(SharedAppTheme.accent)
                    #if os(macOS)
                    .keyboardShortcut("z", modifiers: .command)
                    #endif
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(
                RoundedRectangle(cornerRadius: SharedAppTheme.cornerRadiusMedium, style: .continuous)
                    .fill(SharedAppTheme.elevatedSurface)
                    .shadow(color: .black.opacity(0.3), radius: 12, y: 4)
            )
            .padding(12)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        } else if model.isSending {
            HStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text("Sending…").font(.subheadline.weight(.medium))
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(Capsule().fill(SharedAppTheme.elevatedSurface))
            .padding(12)
        }
    }
}

#if os(macOS)
struct ReplyComposerKeycapBadge: View {
    let shortcutDisplay: String
    var prominent: Bool = false

    var body: some View {
        Text(shortcutDisplay)
            .font(.system(size: 10, weight: .semibold, design: .monospaced))
            .foregroundStyle(prominent ? Color.black.opacity(0.65) : SharedAppTheme.secondaryText)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(prominent ? Color.black.opacity(0.08) : SharedAppTheme.primaryBackground.opacity(0.35))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .strokeBorder(
                        (prominent ? Color.black.opacity(0.65) : SharedAppTheme.secondaryText).opacity(0.28),
                        lineWidth: 0.5
                    )
            )
    }
}
#endif


#if os(macOS)
/// Action button with an inline keycap badge (matches Catch Up control styling).
struct ReplyComposerMacActionButton: View {
    let title: String
    let shortcutDisplay: String
    var systemImage: String? = nil
    var shortcutKey: KeyEquivalent
    var shortcutModifiers: EventModifiers = []
    var style: ReplyComposerMacActionButtonStyle = .secondary
    var isDisabled: Bool = false
    var isLoading: Bool = false
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                if isLoading {
                    ProgressView()
                        .scaleEffect(0.8)
                } else if let systemImage {
                    Image(systemName: systemImage)
                        .font(.system(size: 13, weight: .medium))
                }
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                if !isLoading {
                    Spacer(minLength: 4)
                    shortcutBadge
                }
            }
            .foregroundStyle(foregroundColor)
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .frame(minWidth: minButtonWidth)
            .background(backgroundColor)
            .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(borderColor, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
        .keyboardShortcut(shortcutKey, modifiers: shortcutModifiers)
        .disabled(isDisabled || isLoading)
        .onHover { isHovered = $0 }
        .opacity(isDisabled ? 0.45 : 1)
        .help(helpText)
    }

    private var shortcutBadge: some View {
        ReplyComposerKeycapBadge(shortcutDisplay: shortcutDisplay, prominent: style == .prominent)
    }

    private var minButtonWidth: CGFloat {
        switch style {
        case .prominent: return 108
        case .secondary:
            // Room for label + keycap (e.g. "Quick Reply" + ⌥Q).
            return title.count > 10 ? 168 : 132
        }
    }

    private var helpText: String {
        switch shortcutDisplay {
        case "⌥Q": return "Toggle AI Quick Reply"
        case "⌥G": return "Generate quick reply from your notes"
        case "⌥U": return "Update the first draft with your feedback"
        case "⌥I": return "Insert the first draft into your reply"
        case "⌘S": return "Save draft in Gmail and close"
        case "⌘↩": return "Send reply"
        default: return title
        }
    }

    private var foregroundColor: Color {
        switch style {
        case .prominent: return .black
        case .secondary: return SharedAppTheme.primaryText
        }
    }

    private var backgroundColor: Color {
        switch style {
        case .prominent:
            return isHovered ? SharedAppTheme.accent.opacity(0.88) : SharedAppTheme.accent
        case .secondary:
            return isHovered
                ? SharedAppTheme.secondaryBackground.opacity(0.9)
                : SharedAppTheme.secondaryBackground.opacity(0.55)
        }
    }

    private var borderColor: Color {
        switch style {
        case .prominent: return .clear
        case .secondary: return SharedAppTheme.secondaryText.opacity(isHovered ? 0.22 : 0.12)
        }
    }
}

enum ReplyComposerMacActionButtonStyle {
    case secondary
    case prominent
}
#endif


// MARK: - Catch-up outcome sheet

public struct ReplyCatchUpOutcomeSheet: View {
    let onSelect: (CatchUpReplyOutcome) -> Void

    public var body: some View {
        VStack(spacing: 20) {
            Image(systemName: "paperplane.fill")
                .font(.system(size: 36))
                .foregroundStyle(SharedAppTheme.accent)
            Text("Reply sent")
                .font(.title3.weight(.semibold))
                .foregroundStyle(SharedAppTheme.primaryText)
            Text("What should happen to this email in Catch Up?")
                .font(.subheadline)
                .foregroundStyle(SharedAppTheme.secondaryText)
                .multilineTextAlignment(.center)

            VStack(spacing: 10) {
                outcomeButton(
                    "Mark read & next",
                    icon: "envelope.open.fill",
                    shortcutDisplay: "J",
                    shortcutKey: KeyEquivalent("j"),
                    style: .prominent,
                    outcome: .markReadAndAdvance
                )
                outcomeButton(
                    "Review later & next",
                    icon: "envelope.badge",
                    shortcutDisplay: "F",
                    shortcutKey: KeyEquivalent("f"),
                    style: .secondary,
                    outcome: .keepUnreadAndAdvance
                )
                outcomeButton(
                    "Stay on this email",
                    icon: "arrow.uturn.backward",
                    shortcutDisplay: "Esc",
                    shortcutKey: .escape,
                    style: .secondary,
                    outcome: .stay
                )
            }
        }
        .padding(24)
        .frame(maxWidth: 400)
    }

    private func outcomeButton(
        _ title: String,
        icon: String,
        shortcutDisplay: String,
        shortcutKey: KeyEquivalent,
        style: EmailReadingTriageButtonStyle,
        outcome: CatchUpReplyOutcome
    ) -> some View {
        EmailReadingTriageButton(
            title: title,
            systemImage: icon,
            shortcutDisplay: shortcutDisplay,
            shortcutKey: shortcutKey,
            shortcutModifiers: [],
            style: style,
            isDisabled: false,
            action: { onSelect(outcome) }
        )
        #if os(macOS)
        .help("\(title)  [\(shortcutDisplay)]")
        #endif
    }
}

