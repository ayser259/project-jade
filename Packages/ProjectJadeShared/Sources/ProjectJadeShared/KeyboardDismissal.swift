//
//  KeyboardDismissal.swift
//  ProjectJadeShared
//
//  iOS keyboard dismissal, app-wide: a Done button above the keyboard, drag-to-dismiss in scroll
//  views, and tap-outside-a-text-field to dismiss. No-ops on macOS.
//

import SwiftUI
#if os(iOS)
import UIKit
#endif

public enum KeyboardDismissal {
    /// Ends editing in whatever field has focus.
    @MainActor
    public static func dismiss() {
        #if os(iOS)
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        #endif
    }

    #if os(iOS)
    /// Taps anywhere outside a text field or text view end editing. Installed once per window;
    /// it never blocks the tap from reaching buttons, rows or links underneath.
    @MainActor
    public static func installTapToDismiss() {
        for scene in UIApplication.shared.connectedScenes {
            guard let windowScene = scene as? UIWindowScene else { continue }
            for window in windowScene.windows where !(window.gestureRecognizers ?? []).contains(where: { $0 is TapToDismissRecognizer }) {
                let tap = TapToDismissRecognizer(target: TapToDismissRecognizer.handler, action: #selector(TapToDismissHandler.tapped(_:)))
                tap.cancelsTouchesInView = false
                tap.delegate = TapToDismissRecognizer.handler
                window.addGestureRecognizer(tap)
            }
        }
    }
    #endif
}

#if os(iOS)
private final class TapToDismissRecognizer: UITapGestureRecognizer {
    @MainActor static let handler = TapToDismissHandler()
}

@MainActor
private final class TapToDismissHandler: NSObject, UIGestureRecognizerDelegate {
    @objc func tapped(_ recognizer: UITapGestureRecognizer) {
        recognizer.view?.endEditing(true)
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        // Leave taps inside text inputs (moving the cursor, selecting) alone.
        var view = touch.view
        while let current = view {
            if current is UITextView || current is UITextField || current is UISearchBar { return false }
            view = current.superview
        }
        return true
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        true
    }
}
#endif

public extension View {
    /// Done button above the keyboard plus drag-to-dismiss. Apply inside a NavigationStack.
    func keyboardDismissControls() -> some View {
        #if os(iOS)
        return self
            .scrollDismissesKeyboard(.interactively)
            .toolbar {
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") { KeyboardDismissal.dismiss() }
                        .fontWeight(.semibold)
                }
            }
        #else
        return self
        #endif
    }
}
