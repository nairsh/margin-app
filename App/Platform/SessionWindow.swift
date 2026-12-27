import SwiftUI

/// The window an `AppSession` draws in, so another window can bring it forward (THE-20). iPad: a window is a scene.
@MainActor
final class SessionWindow {
    #if os(macOS)
    private weak var window: NSWindow?
    private var closing: (any NSObjectProtocol)?
    /// False once it is closed; SwiftUI can keep the session a while longer. Not `isVisible`: that is false for a tab
    /// behind another one, and while the app is hidden.
    var isOpen: Bool { window != nil }
    fileprivate func attach(_ window: NSWindow) {
        self.window = window
        if let closing { NotificationCenter.default.removeObserver(closing) }
        closing = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: nil) { [weak self] _ in
            MainActor.assumeIsolated { self?.window = nil }
        }
    }
    func comeForward(failed: @escaping @MainActor () -> Void) { window?.makeKeyAndOrderFront(nil) }
    #else
    private weak var window: UIWindow?
    fileprivate func attach(_ window: UIWindow) { self.window = window }
    private var scene: UIWindowScene? { window?.windowScene }
    /// Also in the background. False once it is closed; SwiftUI can keep the session a while longer.
    var isOpen: Bool { scene.map { $0.activationState != .unattached } ?? false }
    func comeForward(failed: @escaping @MainActor () -> Void) {
        guard let scene else { return }
        UIApplication.shared.activateSceneSession(for: UISceneSessionActivationRequest(session: scene.session)) { _ in
            Task { @MainActor in failed() }
        }
    }
    #endif
}

#if os(macOS)
struct SessionWindowReader: NSViewRepresentable {
    let place: SessionWindow
    func makeNSView(context: Context) -> Reader { Reader(place) }
    func updateNSView(_ view: Reader, context: Context) {}

    final class Reader: NSView {
        private let place: SessionWindow
        init(_ place: SessionWindow) { self.place = place; super.init(frame: .zero) }
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); if let window { place.attach(window) } }
    }
}
#else
struct SessionWindowReader: UIViewRepresentable {
    let place: SessionWindow
    func makeUIView(context: Context) -> Reader { Reader(place) }
    func updateUIView(_ view: Reader, context: Context) {}

    final class Reader: UIView {
        private let place: SessionWindow
        init(_ place: SessionWindow) { self.place = place; super.init(frame: .zero); isUserInteractionEnabled = false }
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
        override func didMoveToWindow() { super.didMoveToWindow(); if let window { place.attach(window) } }
    }
}
#endif
