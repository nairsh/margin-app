#if os(iOS)
import SwiftUI
import UIKit

/// Gives each window the theme chosen in Settings before its first frame. `preferredColorScheme` comes with the first
/// update after that, so a dark Margin on a light iPad flashed white at every launch (UX-073). The launch screen before
/// it belongs to iPadOS and follows the iPad's own setting.
@MainActor
final class WindowTheme: NSObject {
    static let shared = WindowTheme()

    private override init() {
        super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(appeared), name: UIWindow.didBecomeVisibleNotification, object: nil)
    }

    @objc private func appeared(_ note: Notification) {
        if let window = note.object as? UIWindow { apply(to: window) }
    }

    /// The setting changed: open windows follow, or "System" would keep the theme they started with.
    func update() {
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes { scene.windows.forEach(apply) }
    }

    private func apply(to window: UIWindow) {
        // Not the system's own windows (the keyboard) and not an external display.
        guard window.windowLevel == .normal, window.windowScene?.session.role == .windowApplication else { return }
        window.overrideUserInterfaceStyle = switch TestHooks.current.colorScheme ?? Prefs.theme.value.colorScheme {
        case .dark: .dark
        case .light: .light
        default: .unspecified
        }
    }
}
#endif
