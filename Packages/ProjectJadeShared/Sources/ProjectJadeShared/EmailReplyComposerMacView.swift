//
//  EmailReplyComposerMacView.swift
//  ProjectJadeShared
//

#if os(macOS)
import AppKit
import SwiftUI

struct EmailReplyComposerMacView: View {
    @Bindable var model: ReplyDraftViewModel
    var onDismiss: (() -> Void)?
    @Environment(\.dismiss) private var environmentDismiss
    @StateObject private var keyboardMonitor = MacReplyComposerKeyboardMonitor()

    var body: some View {
        VStack(spacing: 0) {
            macToolbar
            Divider().opacity(0.35)
            EmailReplyComposerCoreView(model: model)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(SharedAppTheme.primaryBackground)
        .onAppear {
            Task { await model.refreshQuickReplyAvailability() }
            syncKeyboardMonitor()
            keyboardMonitor.installIfNeeded()
        }
        .onDisappear { keyboardMonitor.remove() }
        .onChange(of: model.isQuickReplyAvailable) { _, _ in scheduleKeyboardMonitorSync() }
        .onChange(of: model.isQuickReplyVisible) { _, _ in scheduleKeyboardMonitorSync() }
        .onChange(of: model.quickReplyAsk) { _, _ in scheduleKeyboardMonitorSync() }
        .onChange(of: model.quickReplyDraft) { _, _ in scheduleKeyboardMonitorSync() }
        .onChange(of: model.isGeneratingQuickReply) { _, _ in scheduleKeyboardMonitorSync() }
        .onChange(of: model.showCatchUpOutcomePrompt) { _, _ in scheduleKeyboardMonitorSync() }
        .onChange(of: model.isBootstrapping) { _, _ in scheduleKeyboardMonitorSync() }
        .onChange(of: model.isSending) { _, _ in scheduleKeyboardMonitorSync() }
        .onChange(of: model.canSend) { _, _ in scheduleKeyboardMonitorSync() }
        .onChange(of: model.canSaveDraft) { _, _ in scheduleKeyboardMonitorSync() }
        .onChange(of: model.bodyText.isEmpty) { _, _ in scheduleKeyboardMonitorSync() }
        .onChange(of: model.requestDismiss) { _, shouldDismiss in
            if shouldDismiss { closeComposer() }
        }
    }

    private func closeComposer() {
        if let onDismiss {
            onDismiss()
        } else {
            environmentDismiss()
        }
    }

    private var macToolbar: some View {
        HStack(spacing: 10) {
            Button {
                Task {
                    if model.sendCountdown != nil { model.undoSend() }
                    await model.cancelReply()
                    closeComposer()
                }
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(SharedAppTheme.secondaryText)
                    .frame(width: 26, height: 26)
                    .background(Circle().fill(SharedAppTheme.secondaryBackground.opacity(0.8)))
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.cancelAction)
            .disabled(model.isSending)
            .help("Discard reply  [Esc]")

            VStack(alignment: .leading, spacing: 1) {
                Text(model.mode.title)
                    .font(.headline)
                    .foregroundStyle(SharedAppTheme.primaryText)
                Text(model.email.subject.isEmpty ? "(No subject)" : model.email.subject)
                    .font(.caption)
                    .foregroundStyle(SharedAppTheme.secondaryText)
                    .lineLimit(1)
            }

            Spacer()

            Button {
                Task { _ = await model.saveDraftManually() }
            } label: {
                HStack(spacing: 6) {
                    if model.isSaving { ProgressView().controlSize(.mini) }
                    Text("Save Draft")
                    ReplyComposerKeycapBadge(shortcutDisplay: "⌘S")
                }
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(SharedAppTheme.primaryText)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Capsule().fill(SharedAppTheme.secondaryBackground.opacity(0.8)))
            }
            .buttonStyle(.plain)
            .disabled(!model.canSaveDraft)
            .help("Save draft in Gmail and close")

            Button {
                withAnimation(.snappy) { model.sendWithUndo() }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "paperplane.fill")
                    Text("Send")
                    ReplyComposerKeycapBadge(shortcutDisplay: "⌘↩", prominent: true)
                }
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.black)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Capsule().fill(model.canSend ? SharedAppTheme.accent : SharedAppTheme.accent.opacity(0.35)))
            }
            .buttonStyle(.plain)
            .disabled(!model.canSend)
            .help("Send reply  [⌘↩]")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(SharedAppTheme.primaryBackground)
    }

    private func scheduleKeyboardMonitorSync() {
        DispatchQueue.main.async { syncKeyboardMonitor() }
    }

    private func syncKeyboardMonitor() {
        keyboardMonitor.canSend = model.canSend
        keyboardMonitor.canSaveDraft = model.canSaveDraft
        keyboardMonitor.isQuickReplyVisible = model.isQuickReplyVisible || model.hasQuickReplyDraft
        keyboardMonitor.showCatchUpOutcomePrompt = model.showCatchUpOutcomePrompt
        keyboardMonitor.canGenerateQuickReply = model.canGenerateQuickReply
        keyboardMonitor.canUpdateQuickReply = model.canUpdateQuickReply
        keyboardMonitor.canInsertQuickReply = model.canInsertQuickReply
        keyboardMonitor.onToggleQuickReply = { model.toggleQuickReplyVisibility() }
        keyboardMonitor.onSend = {
            withAnimation(.snappy) { model.sendWithUndo() }
        }
        keyboardMonitor.onSaveDraft = {
            Task { _ = await model.saveDraftManually() }
        }
        keyboardMonitor.onGenerateQuickReply = {
            Task { await model.generateQuickReply(action: .custom) }
        }
        keyboardMonitor.onUpdateQuickReply = {
            Task { await model.generateQuickReply(action: .custom) }
        }
        keyboardMonitor.onInsertQuickReply = {
            if model.bodyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                model.insertQuickReply()
            } else {
                model.replaceWithQuickReply()
            }
        }
        keyboardMonitor.onOutcomeMarkRead = {
            model.handleCatchUpOutcome(.markReadAndAdvance)
        }
        keyboardMonitor.onOutcomeReviewLater = {
            model.handleCatchUpOutcome(.keepUnreadAndAdvance)
        }
        keyboardMonitor.onOutcomeStay = {
            model.handleCatchUpOutcome(.stay)
        }
    }
}
#endif
