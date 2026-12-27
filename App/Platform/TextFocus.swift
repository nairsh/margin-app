#if os(iOS)
import Observation
import UIKit

/// Whether a text field has the keyboard. UIKit announces it for every field, SwiftUI's and an alert's included, so no
/// field can be forgotten. The Mac asks the key window's first responder instead (MarginCommands).
@MainActor @Observable
final class TextFocus: NSObject {
    static let shared = TextFocus()
    private(set) var isTyping = false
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
    @objc private func update() {
        let typing = fields.allObjects.contains { $0.window?.isKeyWindow == true }
        if isTyping != typing { isTyping = typing }
    }
}
#endif
