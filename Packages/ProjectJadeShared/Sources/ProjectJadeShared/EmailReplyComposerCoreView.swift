//
//  EmailReplyComposerCoreView.swift
//  ProjectJadeShared
//
//  Shared compose body used by iOS and macOS shells.
//  Layout, top to bottom: header fields (From, To chips, Cc/Bcc, Subject), the message,
//  the collapsed original, and the AI bar pinned to the bottom (above the keyboard on iOS).
//

import SwiftUI
import Combine

struct EmailReplyComposerCoreView: View {
    @Bindable var model: ReplyDraftViewModel
    @ObservedObject private var featureFlags = FeatureFlagsStore.shared
    @FocusState private var isEditorFocused: Bool
    @FocusState private var isAskFocused: Bool

    var body: some View {
        Group {
            if let errorMessage = model.errorMessage {
                ContentUnavailableView {
                    Label("Can't start this reply", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(errorMessage)
                }
            } else {
                composeContent
            }
        }
        .background(SharedAppTheme.primaryBackground)
        .task {
            await model.refreshQuickReplyAvailability()
            await model.bootstrap()
        }
        .task {
            try? await Task.sleep(nanoseconds: 350_000_000)
            isEditorFocused = true
        }
        .onDisappear { model.cleanupOnDismissIfNeeded() }
        .onChange(of: featureFlags.isQuickReplyEnabled) { _, _ in
            Task { await model.refreshQuickReplyAvailability() }
        }
        .sheet(isPresented: $model.showCatchUpOutcomePrompt) {
            ReplyCatchUpOutcomeSheet { outcome in
                model.handleCatchUpOutcome(outcome)
            }
            #if os(iOS)
            .presentationDetents([.medium])
            #endif
        }
    }

    private var isLocked: Bool { model.isSending || model.sendCountdown != nil }

    // MARK: Layout

    @ViewBuilder
    private var composeContent: some View {
        #if os(iOS)
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                headerFields
                messageEditor
                    .padding(.horizontal, 16)
                    .padding(.top, 14)
                quoted
                    .padding(.horizontal, 16)
                    .padding(.vertical, 16)
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                ReplyUndoSendBanner(model: model)
                if model.sendCountdown == nil && !model.isSending {
                    ReplyAIBar(model: model, askFocus: $isAskFocused)
                }
            }
            .animation(.snappy, value: model.sendCountdown)
        }
        #else
        VStack(spacing: 0) {
            headerFields
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    messageEditor
                    quoted
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 14)
            }
            .frame(maxHeight: .infinity)
            ReplyUndoSendBanner(model: model)
            if model.sendCountdown == nil && !model.isSending {
                Divider().opacity(0.4)
                ReplyAIBar(model: model, askFocus: $isAskFocused)
            }
        }
        .animation(.snappy, value: model.sendCountdown)
        #endif
    }

    // MARK: Header

    private var headerFields: some View {
        VStack(alignment: .leading, spacing: 0) {
            fieldRow {
                HStack(spacing: 8) {
                    Text("From")
                        .font(.subheadline)
                        .foregroundStyle(SharedAppTheme.secondaryText)
                        .frame(minWidth: 30, alignment: .leading)
                    Text(model.email.account_email)
                        .font(.subheadline)
                        .foregroundStyle(SharedAppTheme.primaryText)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 8)
                    modeMenu
                }
                .padding(.vertical, 10)
            }

            fieldRow {
                if model.isBootstrapping && model.toField.isEmpty {
                    HStack(spacing: 8) {
                        Text("To").font(.subheadline).foregroundStyle(SharedAppTheme.secondaryText)
                        ProgressView().controlSize(.small)
                        Spacer()
                    }
                    .padding(.vertical, 10)
                } else {
                    ReplyRecipientTokenField(
                        label: "To",
                        text: $model.toField,
                        isDisabled: isLocked,
                        trailing: model.showCcBcc ? nil : AnyView(ccBccButton)
                    )
                }
            }

            if model.showCcBcc {
                fieldRow {
                    ReplyRecipientTokenField(label: "Cc", text: $model.ccField, isDisabled: isLocked)
                }
                fieldRow {
                    ReplyRecipientTokenField(label: "Bcc", text: $model.bccField, isDisabled: isLocked)
                }
            }

            fieldRow {
                HStack(spacing: 8) {
                    Text("Subject")
                        .font(.subheadline)
                        .foregroundStyle(SharedAppTheme.secondaryText)
                    TextField("Subject", text: $model.subject)
                        .textFieldStyle(.plain)
                        .font(.subheadline)
                        .foregroundStyle(SharedAppTheme.primaryText)
                        .disabled(isLocked)
                }
                .padding(.vertical, 10)
            }
        }
        .onChange(of: model.toField) { _, _ in model.scheduleAutosave() }
        .onChange(of: model.ccField) { _, _ in model.scheduleAutosave() }
        .onChange(of: model.bccField) { _, _ in model.scheduleAutosave() }
        .onChange(of: model.subject) { _, _ in model.scheduleAutosave() }
    }

    private func fieldRow<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(spacing: 0) {
            content()
                .padding(.horizontal, 16)
            Rectangle()
                .fill(SharedAppTheme.secondaryText.opacity(0.18))
                .frame(height: 0.5)
                .padding(.leading, 16)
        }
    }

    private var ccBccButton: some View {
        Button {
            withAnimation(.snappy) { model.showCcBcc = true }
        } label: {
            Text("Cc/Bcc")
                .font(.caption.weight(.medium))
                .foregroundStyle(SharedAppTheme.accent)
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var modeMenu: some View {
        if model.isReplyAllMeaningful {
            Menu {
                Picker("Reply mode", selection: $model.mode) {
                    ForEach(ReplyMode.allCases) { mode in
                        Label(mode.title, systemImage: mode == .reply ? "arrowshape.turn.up.left" : "arrowshape.turn.up.left.2")
                            .tag(mode)
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Text(model.mode.title)
                    Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold))
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(SharedAppTheme.accent)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Capsule().fill(SharedAppTheme.accent.opacity(0.12)))
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .fixedSize()
            .disabled(isLocked)
        }
    }

    // MARK: Message

    @ViewBuilder
    private var messageEditor: some View {
        #if os(iOS)
        TextField("Write your reply", text: $model.bodyText, axis: .vertical)
            .textFieldStyle(.plain)
            .font(.body)
            .foregroundStyle(SharedAppTheme.primaryText)
            .lineLimit(6...)
            .focused($isEditorFocused)
            .disabled(isLocked)
            .onChange(of: model.bodyText) { _, _ in model.onBodyTextChanged() }
            .overlay(alignment: .bottomTrailing) { statusLine.offset(y: 22) }
        #else
        ZStack(alignment: .topLeading) {
            if model.bodyText.isEmpty {
                Text("Write your reply")
                    .font(.body)
                    .foregroundStyle(SharedAppTheme.secondaryText.opacity(0.7))
                    .padding(.leading, 5)
                    .allowsHitTesting(false)
            }
            TextEditor(text: $model.bodyText)
                .font(.body)
                .foregroundStyle(SharedAppTheme.primaryText)
                .scrollContentBackground(.hidden)
                .scrollDisabled(true)
                .focused($isEditorFocused)
                .disabled(isLocked)
                .onChange(of: model.bodyText) { _, _ in model.onBodyTextChanged() }
        }
        .frame(minHeight: 220, alignment: .topLeading)
        .overlay(alignment: .bottomTrailing) { statusLine.offset(y: 18) }
        #endif
    }

    /// Quiet status in the corner: "Saving…", "Draft saved", send errors.
    @ViewBuilder
    private var statusLine: some View {
        if let error = model.sendError {
            Text(error).font(.caption).foregroundStyle(.red).lineLimit(2)
        } else if model.isSaving {
            Text("Saving…").font(.caption2).foregroundStyle(SharedAppTheme.secondaryText)
        } else if let hint = model.saveHint {
            Text(hint).font(.caption2).foregroundStyle(SharedAppTheme.secondaryText)
                .transition(.opacity)
        }
    }

    private var quoted: some View {
        ReplyQuotedOriginal(
            preview: model.quotedOriginalPreview,
            isExpanded: $model.isQuotedOriginalExpanded
        )
        .padding(.top, 10)
        .onChange(of: model.isQuotedOriginalExpanded) { _, _ in model.scheduleAutosave() }
    }
}
