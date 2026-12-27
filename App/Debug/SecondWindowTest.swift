#if DEBUG && os(iOS)
import UIKit

/// UI tests only (`-MarginSecondWindowTest`): XCTest can't open a second window, so the test posts these.
@MainActor enum SecondWindowTest {
    static func listen() {
        on("open") { UIApplication.shared.activateSceneSession(for: UISceneSessionActivationRequest(role: .windowApplication)) }
        // The simulator would restore the extra window in later tests.
        on("closeOthers") {
            for scene in UIApplication.shared.connectedScenes where scene.activationState == .background {
                UIApplication.shared.requestSceneSessionDestruction(scene.session, options: nil)
            }
        }
    }

    private static var actions: [String: () -> Void] = [:]
    private static func on(_ name: String, _ action: @escaping () -> Void) {
        let name = "com.nairsh.margin.test.window.\(name)"
        actions[name] = action
        CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), nil, { _, _, name, _, _ in
            guard let name = name?.rawValue as String? else { return }
            DispatchQueue.main.async { SecondWindowTest.actions[name]?() }
        }, name as CFString, nil, .deliverImmediately)
    }
}
#endif
