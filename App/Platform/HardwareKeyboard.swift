import Foundation
import GameController
import Observation

/// Whether a keyboard is attached: hints like "⌘K" only help with one. A Mac always has one.
@MainActor @Observable final class HardwareKeyboard {
    static let shared = HardwareKeyboard()
    private(set) var attached = GCKeyboard.coalesced != nil

    private init() {
        #if os(macOS)
        attached = true
        #else
        for name in [Notification.Name.GCKeyboardDidConnect, .GCKeyboardDidDisconnect] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.attached = GCKeyboard.coalesced != nil }
            }
        }
        #endif
    }
}
