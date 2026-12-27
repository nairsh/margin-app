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
    /// The page (from 0) the dragged handle is on.
    private(set) var page: Int?
    @ObservationIgnored private var hiding: Task<Void, Never>?
    @ObservationIgnored private var pause: Task<Void, Never>?
    /// The page shown last in this drag.
    @ObservationIgnored private var gone: Int?

    func scrolled(to progress: CGFloat) {
        let progress = min(1, max(0, progress))
        if page == nil, self.progress != progress { self.progress = progress }
    }
    func moves() {
        hiding?.cancel(); hiding = nil
        if !isShown { isShown = true }
    }
    func rests() {
        guard isShown, page == nil else { return }
        hiding?.cancel()
        hiding = Task { [weak self] in
            try? await Task.sleep(for: .seconds(TestHooks.current.slowMotion ? 60 : 1.5))
            if !Task.isCancelled { self?.isShown = false }
        }
    }

    func drag(to progress: CGFloat, page: Int, go: @escaping (Int) -> Void) {
        moves()
        self.progress = progress
        if self.page != page { self.page = page }
        follow(go)
    }
    func letGo(_ go: (Int) -> Void) {
        pause?.cancel(); pause = nil
        if let page, page != gone { go(page) }
        page = nil; gone = nil
        rests()
    }
    /// The pages come along ten times a second at most: a fast drag passes hundreds, and each one shown has to be read and drawn.
    private func follow(_ go: @escaping (Int) -> Void) {
        guard pause == nil, let page, page != gone else { return }
        gone = page
        go(page)
        pause = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(100))
            guard !Task.isCancelled, let self else { return }
            pause = nil
            follow(go)
        }
    }
}

struct PageFastScrollHandle: View {
    let scroll: PageFastScroll
    let pageCount: Int
    /// Shows a page (from 0).
    let go: (Int) -> Void
    private static let size = CGSize(width: 28, height: 52)
    /// From the finger to the handle's top.
    @State private var grip: CGFloat?
    /// Turns false also when the system takes the touch away.
    @GestureState private var held = false

    var body: some View {
        GeometryReader { track in
            let scrub = PageScrub(pageCount: pageCount, travel: max(0, track.size.height - Self.size.height))
            if scroll.isShown {
                HStack(spacing: 10) {
                    if let page = scroll.page {
                        Text("Page \(page + 1) of \(pageCount)").mText(.calloutMedium).monospacedDigit().foregroundStyle(DS.token.textPrimary)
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
        .onChange(of: held) { _, held in if !held { grip = nil; scroll.letGo(go) } }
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
                    let top = scroll.progress * scrub.travel
                    let grip = grip ?? value.startLocation.y - top
                    self.grip = grip
                    let progress = scrub.progress(handleTop: value.location.y - grip)
                    // A touch alone moves nothing.
                    guard scroll.page != nil || abs(value.translation.height) > 2 else { return }
                    scroll.drag(to: progress, page: scrub.page(at: progress), go: go)
                })
            .accessibilityElement()
            .accessibilityLabel("Scroll through pages")
            .accessibilityValue("Page \(scrub.page(at: scroll.progress) + 1) of \(pageCount)")
            .accessibilityAdjustableAction { direction in
                let page = scrub.page(at: scroll.progress) + (direction == .increment ? 10 : -10)
                go(min(pageCount - 1, max(0, page)))
            }
            .accessibilityIdentifier("fastScrollHandle")
    }
}
#endif
