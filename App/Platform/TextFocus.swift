#if os(iOS)
import Observation
import UIKit

/// Whether a text field has the keyboard. UIKit announces it for every field, SwiftUI's and an alert's included, so no
/// field can be forgotten. The Mac asks the key window's first responder instead (MarginCommands).
@MainActor @Observable
final class TextFocus: NSObject {
    static let shared = TextFocus()
    private(set) var isTyping = false
    /// Where the keyboard is on the screen, `nil` while it is away or floats: a floating one can be moved off the text.
    @ObservationIgnored private(set) var keyboard: CGRect? {
        didSet { if isKeyboardDocked != (keyboard != nil) { isKeyboardDocked = keyboard != nil } }
    }
    /// The on-screen keyboard covers the bottom of the screen. Observed, unlike its place, which changes while it moves.
    private(set) var isKeyboardDocked = false
    @ObservationIgnored private let fields = NSHashTable<UIView>.weakObjects()

    private override init() {
        super.init()
        let center = NotificationCenter.default
        for name in [UITextField.textDidBeginEditingNotification, UITextView.textDidBeginEditingNotification] {
            center.addObserver(self, selector: #selector(began), name: name, object: nil)
        }
        for name in [UITextField.textDidEndEditingNotification, UITextView.textDidEndEditingNotification] {
            center.addObserver(self, selector: #selector(ended), name: name, object: nil)
        }
        center.addObserver(self, selector: #selector(keyboardMoves), name: UIResponder.keyboardWillChangeFrameNotification, object: nil)
        // Another window's field keeps its focus, but gets no keys.
        center.addObserver(self, selector: #selector(update), name: UIWindow.didBecomeKeyNotification, object: nil)
    }

    @objc private func began(_ note: Notification) {
        if let field = note.object as? UIView { fields.add(field) }
        update()
    }
    @objc private func ended(_ note: Notification) {
        if let field = note.object as? UIView { fields.remove(field) }
        update()
    }
    @objc private func keyboardMoves(_ note: Notification) {
        guard let frame = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else { return }
        let screen = (note.object as? UIScreen ?? UIScreen.main).bounds
        keyboard = frame.height > 0 && frame.minY < screen.maxY && frame.maxY >= screen.maxY - 1 ? frame : nil
    }
    @objc private func update() {
        let typing = fields.allObjects.contains { $0.window?.isKeyWindow == true }
        if isTyping != typing { isTyping = typing }
    }
}
#endif
