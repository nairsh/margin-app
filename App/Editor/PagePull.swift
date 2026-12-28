#if os(iOS)
import MarginCore
import SwiftUI

/// Pulling past the last page (THE-131; the rules are in `PullToAddPage`). Its own observable object, so a pull redraws
/// only its hint and not the whole editor.
@MainActor @Observable
final class PagePull {
    private(set) var stage = PullToAddPage.Stage.none
    @ObservationIgnored private var pull = PullToAddPage()
    /// A finger holds the pages.
    @ObservationIgnored private var touching = false
    @ObservationIgnored private var past: CGFloat = 0
    @ObservationIgnored private var holding: Task<Void, Never>?

    func scrolled(past: CGFloat) {
        self.past = past
        if touching { update() }
    }
    func touched() { touching = true; update() }
    /// The finger is up: whether to add a page.
    func released() -> Bool {
        guard touching else { return false }
        touching = false
        let adds = pull.ended()
        show()
        return adds
    }

    private func update() {
        pull.moved(past: past, at: ProcessInfo.processInfo.systemUptime)
        show()
    }
    private func show() {
        if stage != pull.stage { stage = pull.stage }
        if pull.stage != .holding { holding?.cancel(); holding = nil } else if holding == nil {
            // A finger that keeps still reports nothing.
            holding = Task { [weak self] in
                try? await Task.sleep(for: .seconds(PullToAddPage.hold + 0.02))
                guard !Task.isCancelled, let self else { return }
                holding = nil
                if touching { update() }
            }
        }
    }
}

/// Under the last page while it is pulled up: what holding and letting go will do.
struct PagePullHint: View {
    let pull: PagePull
    let direction: PageDirection

    var body: some View {
        ZStack {
            if pull.stage != .none {
                HStack(spacing: 8) {
                    ZStack {
                        Circle().stroke(DS.token.borderSeparator, lineWidth: 2)
                        Circle().trim(from: 0, to: pull.stage == .pulling ? 0 : 1).stroke(DS.token.accentBlue, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                            .animation(pull.stage == .holding ? .linear(duration: PullToAddPage.hold) : nil, value: pull.stage)
                        Image(systemName: "plus").font(.system(size: 11, weight: .bold))
                            .foregroundStyle(pull.stage == .ready ? DS.token.accentBlue : DS.token.textSecondary)
                    }
                    .frame(width: 22, height: 22)
                    // The words beside it change and move it: the ring goes along at once, and its slow fill animates only itself.
                    .geometryGroup()
                    Text(text).mText(.calloutMedium).foregroundStyle(DS.token.textPrimary)
                }
                .padding(.leading, 10).padding(.trailing, 14).frame(height: 40)
                .background(DS.token.surfaceRaised, in: Capsule())
                .overlay(Capsule().strokeBorder(DS.token.borderSubtle))
                // Gone at once when the finger lifts: the new page is on its way.
                .transition(.asymmetric(insertion: DS.motion.fade, removal: .identity))
            }
        }
        .animation(DS.motion.quick, value: pull.stage == .none)
        .sensoryFeedback(trigger: pull.stage) { _, stage in stage == .ready ? .impact : nil }
        .allowsHitTesting(false)
        .accessibilityElement(children: .combine).accessibilityIdentifier("pullToAddPageHint")
    }

    private var text: String {
        switch pull.stage {
        case .none, .pulling: direction == .vertical ? "Pull up and hold to add a page" : "Pull left and hold to add a page"
        case .holding: "Keep holding…"
        case .ready: "Release to add a page"
        }
    }
}
#endif
