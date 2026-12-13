//
//  MacScrollIndicators.swift
//  ProjectJadeMac
//
//  With a mouse attached (or "Show scroll bars: Always"), macOS draws the legacy always-on
//  scroller track, which looks out of place in the app's dark chrome. Keep the native thin
//  overlay scroller when the system uses it, and hide the legacy track otherwise
//  (trackpad and mouse-wheel scrolling still work).
//

import AppKit
import SwiftUI

private struct MacScrollIndicatorStyle: ViewModifier {
    @State private var usesLegacyScrollers = NSScroller.preferredScrollerStyle == .legacy

    func body(content: Content) -> some View {
        content
            .scrollIndicators(usesLegacyScrollers ? .hidden : .automatic)
            .onReceive(NotificationCenter.default.publisher(for: NSScroller.preferredScrollerStyleDidChangeNotification)) { _ in
                usesLegacyScrollers = NSScroller.preferredScrollerStyle == .legacy
            }
    }
}

extension View {
    /// Native overlay scrollers only; never the legacy always-visible track.
    func macAppScrollIndicators() -> some View {
        modifier(MacScrollIndicatorStyle())
    }
}
