import MarginCore
import SwiftUI

/// The errors of one window and the sheets open in it. The window and every sheet carry the same alert, and only the
/// top one shows it (`SheetStack`), so an error is seen at once, also while a sheet is open (THE-63).
@MainActor @Observable
final class WindowErrors {
    private let session: AppSession
    private(set) var sheets = SheetStack()

    init(session: AppSession) { self.session = session }

    /// What failed: in the window, or in a notebook on screen.
    var message: String? {
        SheetStack.errorText([session.errorMessage, session.editor?.errorMessage, session.inactiveSplitEditor?.errorMessage])
    }
    func confirm() {
        session.errorMessage = nil
        session.editor?.errorMessage = nil
        session.inactiveSplitEditor?.errorMessage = nil
    }

    func opened(_ sheet: UUID, isMenu: Bool) {
        sheets.opened(sheet)
        session.dropPassingNotices()
        #if DEBUG
        if !isMenu { session.failWhileSheetIsOpen() }
        #endif
    }
    func closed(_ sheet: UUID) { sheets.closed(sheet) }
}

extension EnvironmentValues {
    /// nil outside a notebook window (the Mac's Settings and Presentation windows).
    @Entry var windowErrors: WindowErrors? = nil
}

extension View {
    /// On the content of every sheet in a notebook window: errors show over it, and the page's keys and ⌘N wait for it.
    /// `isSheet`: false while the same content sits beside the page instead (the Ask AI panel).
    /// `isMenu`: a dropdown, which works the same way but isn't a sheet to the UI tests' error hook.
    func windowSheet(isSheet: Bool = true, isMenu: Bool = false) -> some View { modifier(WindowSheet(isSheet: isSheet, isMenu: isMenu)) }

    /// The window's own copy of the alert, and the state its sheets read.
    func windowErrors(_ errors: WindowErrors) -> some View {
        modifier(ErrorAlert(errors: errors, sheet: nil)).environment(\.windowErrors, errors)
    }
}

private struct WindowSheet: ViewModifier {
    let isSheet: Bool
    let isMenu: Bool
    @Environment(\.windowErrors) private var errors
    @State private var id = UUID()

    func body(content: Content) -> some View {
        content
            .modifier(ErrorAlert(errors: errors, sheet: id))
            .onAppear { if isSheet { errors?.opened(id, isMenu: isMenu) } }
            .onChange(of: isSheet) { _, isSheet in if isSheet { errors?.opened(id, isMenu: isMenu) } else { errors?.closed(id) } }
            .onDisappear { errors?.closed(id) }
    }
}

private struct ErrorAlert: ViewModifier {
    let errors: WindowErrors?
    let sheet: UUID?

    func body(content: Content) -> some View {
        let message = errors.flatMap { $0.sheets.showsErrors(on: sheet) ? $0.message : nil }
        // Only OK clears the error. An alert that goes away with its sheet hasn't been read: what is under it shows it.
        content.alert("Something went wrong", isPresented: Binding(get: { message != nil }, set: { _ in })) {
            Button("OK") { errors?.confirm() }
        } message: { Text(message ?? "") }
    }
}

extension Binding {
    /// True while there is a value; false clears it. For dialogs and popovers about an optional item.
    func isPresent<Wrapped: Sendable>() -> Binding<Bool> where Value == Wrapped? {
        Binding<Bool>(get: { wrappedValue != nil }, set: { if !$0 { wrappedValue = nil } })
    }
}

extension View {
    /// An alert with an OK button for a message that is nil until something fails.
    func messageAlert(_ title: String, message: Binding<String?>) -> some View {
        alert(title, isPresented: message.isPresent()) { Button("OK") {} } message: { Text(message.wrappedValue ?? "") }
    }
}
