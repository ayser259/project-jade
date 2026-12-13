#if os(iOS)
import UIKit

/// Bounds of the screen showing the app's foreground window scene. Replaces the deprecated `UIScreen.main`.
@MainActor
public enum ActiveScreen {
    public static var bounds: CGRect {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first
        return scene?.screen.bounds ?? CGRect(x: 0, y: 0, width: 390, height: 844)
    }
}
#endif
