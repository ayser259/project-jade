//
//  EmailReplyComposerIOSView.swift
//  ProjectJadeShared
//

#if os(iOS)
import SwiftUI

struct EmailReplyComposerIOSView: View {
    @Bindable var model: ReplyDraftViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var showCloseOptions = false

    var body: some View {
        NavigationStack {
            EmailReplyComposerCoreView(model: model)
                .keyboardDismissControls()
                .navigationTitle(model.email.subject.isEmpty ? model.mode.title : model.email.subject)
                .navigationBarTitleDisplayMode(.inline)
                .toolbarBackground(SharedAppTheme.primaryBackground, for: .navigationBar)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { closeTapped() }
                            .disabled(model.isSending)
                            .confirmationDialog("", isPresented: $showCloseOptions, titleVisibility: .hidden) {
                                Button("Delete Draft", role: .destructive) {
                                    Task {
                                        await model.cancelReply()
                                        dismiss()
                                    }
                                }
                                Button("Save Draft") {
                                    Task { _ = await model.saveDraftManually() }
                                }
                                Button("Keep Editing", role: .cancel) {}
                            }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button {
                            KeyboardDismissal.dismiss()
                            withAnimation(.snappy) { model.sendWithUndo() }
                        } label: {
                            Image(systemName: "arrow.up.circle.fill")
                                .font(.system(size: 26))
                                .symbolRenderingMode(.palette)
                                .foregroundStyle(.black, model.canSend ? SharedAppTheme.accent : SharedAppTheme.secondaryText.opacity(0.35))
                        }
                        .disabled(!model.canSend)
                        .accessibilityLabel("Send")
                    }
                }
        }
        .tint(SharedAppTheme.accent)
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .interactiveDismissDisabled(model.isSending || model.sendCountdown != nil || hasContent)
        .onChange(of: model.requestDismiss) { _, shouldDismiss in
            if shouldDismiss { dismiss() }
        }
    }

    private var hasContent: Bool {
        !model.bodyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func closeTapped() {
        if model.sendCountdown != nil { model.undoSend() }
        if hasContent {
            showCloseOptions = true
        } else {
            Task {
                await model.cancelReply()
                dismiss()
            }
        }
    }
}
#endif
