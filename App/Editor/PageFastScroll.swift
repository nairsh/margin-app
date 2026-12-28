#if os(iOS)
import MarginCore
import SwiftUI

/// The handle at the right edge of a long document (UX-110; the rules are in `PageScrub`). Its own observable object, so a
/// scroll step redraws only the handle and not the whole editor.
@MainActor @Observable
final class PageFastScroll {
    /// On while the pages scroll and shortly after, so it is in nobody's way while writing.
    private(set) var isShown = false
    private(set) var progress: CGFloat = 0
    /// The handle is being dragged, not only touched.
    private(set) var isDragged = false
    /// A finger is on it.
    @ObservationIgnored private(set) var isHeld = false
    /// Where the pages are, also while the handle is ahead of them.
    @ObservationIgnored private var scrolled: CGFloat = 0
    /// Where this drag took the pages last.
    @ObservationIgnored private var gone: CGFloat?
    @ObservationIgnored private var hiding: Task<Void, Never>?
    @ObservationIgnored private var pause: Task<Void, Never>?

    func scrolled(to progress: CGFloat) {
        scrolled = progress
        if !isDragged, self.progress != progress { self.progress = progress }
    }
    func moves() {
        hiding?.cancel(); hiding = nil
        if !isShown { isShown = true }
    }
    func rests() {
        guard isShown, !isHeld else { return }
        hiding?.cancel()
        hiding = Task { [weak self] in
            try? await Task.sleep(for: .seconds(TestHooks.current.slowMotion ? 60 : 1.5))
            if !Task.isCancelled { self?.isShown = false }
        }
    }

    /// A finger that waits on the handle keeps it.
    func touched() { isHeld = true; moves() }
    /// `go` shows the place and says whether it could.
    func drag(to progress: CGFloat, go: @escaping (CGFloat) -> Bool) {
        guard isHeld else { return }
        if !isDragged { isDragged = true }
        self.progress = progress
        follow(go)
    }
    func letGo(_ go: (CGFloat) -> Bool) {
        guard isHeld else { return }
        // Where the pages couldn't follow, the handle goes back to them.
        if isDragged, progress != gone, !go(progress) { progress = scrolled }
        ends()
        rests()
    }
    /// The pen writes, so what lies on the handle is the hand: it takes the pages nowhere, and the handle goes.
    func drop() {
        if isDragged { progress = scrolled }
        ends()
        hiding?.cancel(); hiding = nil
        if isShown { isShown = false }
    }
    private func ends() {
        pause?.cancel(); pause = nil
        gone = nil; isHeld = false
        if isDragged { isDragged = false }
    }
    /// The pages come along ten times a second at most: a fast drag passes hundreds, and each one shown has to be read and drawn.
    private func follow(_ go: @escaping (CGFloat) -> Bool) {
        guard pause == nil, isDragged, progress != gone else { return }
        let went = go(progress)
        if went { gone = progress }
        pause = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(100))
            guard !Task.isCancelled, let self else { return }
            pause = nil
            if went { follow(go) }   // refused: the next movement or letting go tries again
        }
    }
}

struct PageFastScrollHandle: View {
    let scroll: PageFastScroll
    let stack: PageStackGeometry
    let isDrawing: () -> Bool
    /// Scrolls to a place, 0 to 1. False: not now.
    let go: (CGFloat) -> Bool
    /// Shows a page (from 0).
    let showPage: (Int) -> Void
    private static let size = CGSize(width: 28, height: 52)
    /// From the finger to the handle's top.
    @State private var grip: CGFloat?
    /// Turns false also when the system takes the touch away.
    @GestureState private var held = false
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    private var pageCount: Int { stack.pageSizes.count }

    var body: some View {
        GeometryReader { track in
            let scrub = PageScrub(travel: max(0, track.size.height - Self.size.height))
            // VoiceOver needs the time to find it.
            if scroll.isShown || voiceOver {
                HStack(spacing: 10) {
                    if scroll.isDragged {
                        Text("Page \(stack.page(atProgress: scroll.progress) + 1) of \(pageCount)").mText(.calloutMedium).monospacedDigit().foregroundStyle(DS.token.textPrimary)
                            .fixedSize().padding(.horizontal, 14).frame(height: 36)
                            .background(DS.token.surfaceRaised, in: Capsule())
                            .overlay(Capsule().strokeBorder(DS.token.borderSubtle))
                            .mElevation(.popover)
                            .allowsHitTesting(false).accessibilityHidden(true)
                    }
                    handle(scrub)
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
                .offset(y: scroll.progress * scrub.travel)
                .transition(DS.motion.fade)
            }
        }
        .coordinateSpace(.named("fastScroll"))
        .animation(DS.motion.quick, value: scroll.isShown)
        .onChange(of: held) { _, held in
            if held { scroll.touched() } else { grip = nil; scroll.letGo(go) }
        }
        .onChange(of: isDrawing()) { _, drawing in if drawing { grip = nil; scroll.drop() } }
        .sensoryFeedback(.selection, trigger: held) { _, held in held }
    }

    private func handle(_ scrub: PageScrub) -> some View {
        Image(systemName: "chevron.up.chevron.down").mText(.calloutMedium)
            .foregroundStyle(held ? DS.token.accentBlue : DS.token.textSecondary)
            .frame(width: Self.size.width, height: Self.size.height)
            .background(DS.token.surfaceRaised, in: Capsule())
            .overlay(Capsule().strokeBorder(DS.token.borderSeparator))
            .padding(.leading, 12).padding(.trailing, 4)   // 44 pt to touch
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("fastScroll"))
                .updating($held) { _, held, _ in held = true }
                .onChanged { value in
                    // A touch moves nothing, nor does a hand that shifts a little. From there on the handle goes along without a hop.
                    guard grip != nil || (scroll.isHeld && abs(value.translation.height) > 10) else { return }
                    let toTop = grip ?? value.location.y - scroll.progress * scrub.travel
                    grip = toTop
                    scroll.drag(to: scrub.progress(handleTop: value.location.y - toTop), go: go)
                })
            .accessibilityElement()
            .accessibilityLabel("Scroll through pages")
            .accessibilityValue("Page \(stack.page(atProgress: scroll.progress) + 1) of \(pageCount)")
            .accessibilityAdjustableAction { direction in
                let page = stack.page(atProgress: scroll.progress) + (direction == .increment ? 10 : -10)
                showPage(min(pageCount - 1, max(0, page)))
                scroll.moves(); scroll.rests()
            }
            .accessibilityIdentifier("fastScrollHandle")
    }
}
#endif
