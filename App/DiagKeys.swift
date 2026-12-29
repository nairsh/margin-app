#if os(iOS)
import UIKit

/// Diagnostic only: never merge.
@MainActor enum DiagKeys {
    static var log: [String] = []
    static let label = UILabel()
    static func install() {
        let a = class_getInstanceMethod(UIApplication.self, #selector(UIApplication.sendEvent(_:)))!
        let b = class_getInstanceMethod(UIApplication.self, #selector(UIApplication.diag_sendEvent(_:)))!
        method_exchangeImplementations(a, b)
    }
    static func add(_ s: String) {
        log.append("\(Int(ProcessInfo.processInfo.systemUptime * 1000) % 1_000_000) \(s)")
        log = Array(log.suffix(14))
        guard let w = UIApplication.shared.connectedScenes.compactMap({ ($0 as? UIWindowScene)?.keyWindow }).first else { return }
        if label.superview !== w {
            label.isAccessibilityElement = true
            label.accessibilityIdentifier = "diagKeys"
            label.frame = CGRect(x: 0, y: 0, width: 4, height: 4)
            label.isUserInteractionEnabled = false
            w.addSubview(label)
        }
        label.accessibilityLabel = log.joined(separator: " | ")
    }
    static func first(_ v: UIView) -> UIView? {
        if v.isFirstResponder { return v }
        for s in v.subviews { if let f = first(s) { return f } }
        return nil
    }
}

extension UIApplication {
    @objc func diag_sendEvent(_ event: UIEvent) {
        if let p = event as? UIPressesEvent {
            for press in p.allPresses {
                guard let key = press.key, press.phase == .began || press.phase == .ended || press.phase == .cancelled else { continue }
                let w = connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first
                let f = w.flatMap(DiagKeys.first).map { String(describing: type(of: $0)) } ?? "none"
                DiagKeys.add("key\(key.keyCode.rawValue) mod\(key.modifierFlags.rawValue >> 16) ph\(press.phase.rawValue) first=\(f.prefix(24)) win=\(w.map { String(describing: type(of: $0)) } ?? "nil")")
            }
        }
        diag_sendEvent(event)
    }
}
#endif
