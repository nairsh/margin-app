import SwiftUI

extension View {
    /// While `shown`, the text field of the alert opens with its text selected and has a clear button: typing replaces a
    /// name like "Untitled Notebook" (UX-087). A SwiftUI alert has no way to ask for either. The Mac selects by itself.
    func selectsAlertText(while shown: Bool) -> some View {
        #if os(iOS)
        onReceive(NotificationCenter.default.publisher(for: UITextField.textDidBeginEditingNotification)) { note in
            guard shown, let field = note.object as? UITextField else { return }
            field.clearButtonMode = .whileEditing
            DispatchQueue.main.async { field.selectAll(nil) }   // UIKit places the cursor after this call
        }
        #else
        self
        #endif
    }
}
