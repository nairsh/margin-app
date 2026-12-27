import SwiftUI
#if os(macOS)
import AppKit
#endif

// Fast dark tooltip (ref 034: "Pen (P)"). The system `.help` tooltip waits about a second and is light;
// this one shows after `DS.motion.tooltipDelay`, sits just under the control and never takes mouse events.
// Usage: `.dsTooltip("Pen (P)")` or `.dsTooltip("Pen", shortcut: "P")`. Keep the accessibility label on the control.

extension DS.metric {
    static let tooltipGap: CGFloat = 4              // control bottom to tooltip top
    static let tooltipInset = CGSize(width: 7, height: 3)
    static let tooltipScreenMargin: CGFloat = 6
}

extension DS.radius {
    static let tooltip: CGFloat = 5
}

extension DS.motion {
    /// Seconds of hover before the tooltip shows. The reference appears "quickly"; unmeasured, so a tunable estimate.
    static let tooltipDelay: Double = 0.30
    /// Moving straight to a neighbouring control shows its tooltip almost at once.
    static let tooltipWarmDelay: Double = 0.05
    static let tooltipWarmWindow: Double = 0.5
}

extension View {
    func dsTooltip(_ text: String, shortcut: String? = nil) -> some View {
        #if os(macOS)
        modifier(DSTooltipModifier(text: shortcut.map { "\(text) (\($0))" } ?? text))
        #else
        help(shortcut.map { "\(text) (\($0))" } ?? text)
        #endif
    }
}

struct DSTooltipBubble: View {
    let text: String
    var body: some View {
        Text(text).font(MTextStyle.macSection.font).foregroundStyle(.white).lineLimit(1).fixedSize()
            .padding(.horizontal, DS.metric.tooltipInset.width).padding(.vertical, DS.metric.tooltipInset.height)
            .background(RoundedRectangle(cornerRadius: DS.radius.tooltip).fill(.black.opacity(0.92)))   // near-black in both appearances (ref 034)
    }
}

#if os(macOS)
private final class DSTooltipAnchorBox { weak var view: NSView? }

private struct DSTooltipAnchor: NSViewRepresentable {
    let box: DSTooltipAnchorBox
    func makeNSView(context: Context) -> NSView {
        let view = NoHitView()
        box.view = view
        return view
    }
    func updateNSView(_ view: NSView, context: Context) { box.view = view }
    private final class NoHitView: NSView { override func hitTest(_ point: NSPoint) -> NSView? { nil } }
}

private struct DSTooltipModifier: ViewModifier {
    let text: String
    @State private var box = DSTooltipAnchorBox()
    @State private var token = UUID()
    func body(content: Content) -> some View {
        content
            .background(DSTooltipAnchor(box: box))
            .onHover { inside in
                if inside { if let view = box.view { DSTooltipController.shared.schedule(text, anchor: view, owner: token) } }
                else { DSTooltipController.shared.hide(owner: token) }
            }
            .onDisappear { DSTooltipController.shared.hide(owner: token) }
    }
}

/// One tooltip window at a time. A borderless, click-through child window, so it can overhang popovers and the title bar.
@MainActor private final class DSTooltipController {
    static let shared = DSTooltipController()
    private var panel: NSPanel?
    private var pending: Task<Void, Never>?
    private var monitor: Any?
    private var owner: UUID?
    private var lastHidden: Date?

    func schedule(_ text: String, anchor: NSView, owner: UUID) {
        cancel()
        self.owner = owner
        let warm = lastHidden.map { Date().timeIntervalSince($0) < DS.motion.tooltipWarmWindow } ?? false
        let delay = warm ? DS.motion.tooltipWarmDelay : DS.motion.tooltipDelay
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown, .scrollWheel]) { [weak self] event in
            MainActor.assumeIsolated { self?.hideNow() }
            return event
        }
        pending = Task { @MainActor [weak self, weak anchor] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self, let anchor, anchor.window?.isKeyWindow == true else { return }
            self.show(text, anchor: anchor)
        }
    }

    func hide(owner: UUID) {
        guard self.owner == owner else { return }
        hideNow()
    }

    private func cancel() {
        pending?.cancel()
        pending = nil
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    private func hideNow() {
        let wasShown = panel?.isVisible == true
        cancel()
        owner = nil
        if let panel { panel.parent?.removeChildWindow(panel); panel.orderOut(nil) }
        if wasShown { lastHidden = Date() }
    }

    private func show(_ text: String, anchor: NSView) {
        guard let window = anchor.window else { return }
        let host = NSHostingView(rootView: DSTooltipBubble(text: text))
        let size = host.fittingSize
        let rect = window.convertToScreen(anchor.convert(anchor.bounds, to: nil))
        let bounds = (window.screen ?? NSScreen.main)?.visibleFrame ?? .zero
        let margin = DS.metric.tooltipScreenMargin
        var origin = CGPoint(x: rect.midX - size.width / 2, y: rect.minY - DS.metric.tooltipGap - size.height) // screen y grows upward
        if origin.y < bounds.minY + margin { origin.y = rect.maxY + DS.metric.tooltipGap }                    // no room below: go above
        origin.x = min(max(origin.x, bounds.minX + margin), bounds.maxX - size.width - margin)
        let panel = self.panel ?? NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.isReleasedWhenClosed = false
        panel.contentView = host
        panel.setFrame(NSRect(origin: origin, size: size), display: true)
        panel.parent?.removeChildWindow(panel)
        window.addChildWindow(panel, ordered: .above)
        panel.orderFront(nil)
        self.panel = panel
    }
}
#endif
