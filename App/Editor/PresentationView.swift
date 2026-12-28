import MarginCore
import Observation
import SwiftUI

@MainActor @Observable
final class PresentationState {
    var editor: EditorState?
    var pageID: UUID?
    var laser = true
    var samples: [LaserTrail.Sample] = []
    var externalConnected = false
    /// UI tests lengthen it (MarginLaserFade) so a screenshot can catch the trail.
    let fade: TimeInterval = {
        TestHooks.current.laserFade > 0 ? TestHooks.current.laserFade : LaserTrail.defaultFade
    }()
    private var clearTask: Task<Void, Never>?
    /// The page shown and the ones beside it, drawn ahead.
    private var ready: [UUID: (modifiedAt: Date, image: CGImage)] = [:]
    private var drawing: Set<UUID> = []
    var pages: [PageInfo] { editor?.document.notebook.pages ?? [] }
    var index: Int { pages.firstIndex { $0.id == pageID } ?? 0 }
    var page: PageInfo? { pages.first { $0.id == pageID } ?? pages.first }
    func start(editor: EditorState, pageID: UUID?) {
        self.editor = editor
        self.pageID = pageID ?? editor.document.notebook.pages.first?.id
        samples = []
        #if os(iOS)
        ExternalDisplaySceneDelegate.refresh()
        #endif
    }
    func stop() {
        clearTask?.cancel(); samples = []; editor = nil; pageID = nil; ready = [:]; drawing = []
        #if os(iOS)
        ExternalDisplaySceneDelegate.refresh()
        #endif
    }
    func move(_ delta: Int) {
        guard !pages.isEmpty else { return }
        pageID = pages[min(max(0, index + delta), pages.count - 1)].id
        samples = []
        drawAhead()
    }
    /// Draws the first page. A page that takes longer than 0.3 s is not waited for.
    func prepare() async {
        drawAhead()
        for _ in 0..<15 {
            guard let page, picture(of: page) == nil else { return }
            try? await Task.sleep(for: .milliseconds(20))
        }
    }
    /// The page as it is now. Nothing when it was edited since it was drawn: on the Mac the notebook stays open beside this.
    func picture(of page: PageInfo) -> CGImage? {
        ready[page.id].flatMap { $0.modifiedAt == page.modifiedAt ? $0.image : nil }
    }
    private var near: [PageInfo] { [index, index + 1, index - 1].filter(pages.indices.contains).map { pages[$0] } }
    /// Changes when one of the pages drawn ahead is edited.
    var nearEdits: [Date] { near.map(\.modifiedAt) }
    func drawAhead() {
        guard let document = editor?.document, !pages.isEmpty else { return }
        let near = near
        let ids = Set(near.map(\.id))
        ready = ready.filter { ids.contains($0.key) }
        for page in near where picture(of: page) == nil && !drawing.contains(page.id) {
            drawing.insert(page.id)
            Task { [weak self] in
                let image = try? await ReadOnlyPage.draw(page, of: document)
                guard let self else { return }
                drawing.remove(page.id)
                guard let image, editor?.document === document else { return }
                ready[page.id] = (page.modifiedAt, image)
                if pages.contains(where: { $0.id == page.id && $0.modifiedAt != page.modifiedAt }) { drawAhead() }   // edited meanwhile
            }
        }
    }
    /// Normalised page coordinates let the external display use a different resolution.
    func point(_ location: CGPoint, size: CGSize) {
        guard laser, size.width > 0, size.height > 0 else { return }
        let now = Date.timeIntervalSinceReferenceDate
        samples.removeAll { now - $0.time >= fade }
        samples.append(.init(point: CGPoint(x: location.x / size.width, y: location.y / size.height), time: now))
        if samples.count > 512 { samples.removeFirst(samples.count - 512) }
        clearTask?.cancel()
        clearTask = Task { [weak self] in
            guard let fade = self?.fade else { return }
            do { try await Task.sleep(for: .seconds(fade)) } catch { return }
            self?.samples = []
        }
    }
}

struct PresentationView: View {
    @Bindable var state: PresentationState
    let controls: Bool
    var finish: () -> Void = {}
    @State private var showControls = true
    @Environment(\.mPhoneLayout) private var compact
    @Environment(\.mWindowButtons) private var windowButtons
    #if os(macOS)
    @Environment(\.dismissWindow) private var dismissWindow
    #endif
    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let page = state.page, let editor = state.editor {
                GeometryReader { geometry in
                    let scale = min(geometry.size.width / page.size.width, geometry.size.height / page.size.height)
                    let size = CGSize(width: page.size.width * scale, height: page.size.height * scale)
                    pageWithLaser(page, editor)
                    .frame(width: size.width, height: size.height)
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                        if controls { state.point(value.location, size: size) }
                    })
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityElement()
                    .accessibilityLabel("Page \(state.index + 1) of \(state.pages.count)")
                    .accessibilityAction(named: "Next page") { state.move(1) }
                    .accessibilityAction(named: "Previous page") { state.move(-1) }
                    .accessibilityIdentifier("presentationPage")
                    .accessibilityValue(TestHooks.current.debugValues ? (state.samples.isEmpty ? "Laser faded" : "Laser visible") : "")
                }
            } else {
                Text("Choose Present in a notebook to begin.").foregroundStyle(.white)
            }
            if controls {
                VStack {
                    if showControls {
                        // Away from the top edge, like the page buttons below: there a tap can reach the system instead.
                        HStack(alignment: .top) {
                            Button { done() } label: { Label("Done", systemImage: "xmark").tapTarget() }.accessibilityIdentifier("endPresentationButton")
                                .presentationPill()
                            Spacer()
                            HStack(spacing: 16) {
                                if state.externalConnected {
                                    Label("Presenting on external display", systemImage: "display.2").labelStyle(PresentationLabelStyle(iconOnly: compact))
                                        .accessibilityElement(children: .ignore).accessibilityLabel("Presenting on external display")
                                }
                                Button { state.laser.toggle() } label: { Label("Laser", systemImage: "laser.burst").tapTarget() }
                                    .accessibilityValue(state.laser ? "On" : "Off").accessibilityIdentifier("presentationLaserButton")
                                Button { showControls = false } label: { Label("Hide Controls", systemImage: "eye.slash").labelStyle(PresentationLabelStyle(iconOnly: compact)).tapTarget() }
                                    .accessibilityLabel("Hide presentation controls")
                            }
                            .presentationPill()
                        }.padding(.leading, windowButtons).padding(16)
                    }
                    Spacer()
                    HStack(spacing: 20) {
                        if showControls {
                            Button { state.move(-1) } label: { Image(systemName: "chevron.left").tapTarget() }.disabled(state.index == 0).accessibilityLabel("Previous page")
                            Text("Page \(state.index + 1) of \(state.pages.count)").monospacedDigit().accessibilityIdentifier("presentationPageLabel")
                            Button { state.move(1) } label: { Image(systemName: "chevron.right").tapTarget() }.disabled(state.index + 1 >= state.pages.count).accessibilityLabel("Next page").accessibilityIdentifier("presentationNextButton")
                        } else {
                            // Away from the screen edges, where a tap can reach the system instead.
                            Button { showControls = true } label: { Image(systemName: "eye").tapTarget() }.accessibilityLabel("Show presentation controls")
                        }
                    }.presentationPill(opacity: showControls ? 0.75 : 0.55).padding(16)
                        .frame(maxWidth: .infinity, alignment: showControls ? .center : .trailing)
                }.foregroundStyle(.white).buttonStyle(.plain)
                // Keys (and clickers, which send arrows) keep working with the controls hidden.
                // Hidden or zero-size buttons lose their shortcuts, so these are 1 pt and nearly transparent.
                HStack(spacing: 0) {
                    Button("End presentation") { done() }.keyboardShortcut(.escape, modifiers: [])
                    Button("Previous page") { state.move(-1) }.keyboardShortcut(.leftArrow, modifiers: [])
                    Button("Next page") { state.move(1) }.keyboardShortcut(.rightArrow, modifiers: [])
                }.buttonStyle(.plain).frame(width: 1, height: 1).clipped().opacity(0.01)
                .allowsHitTesting(false).accessibilityHidden(true)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
        // Always drawn on black: dark text styles keep "Loading preview…" readable in light mode too.
        .environment(\.colorScheme, .dark)
        #if os(iOS)
        .statusBarHidden().persistentSystemOverlays(.hidden)
        #endif
        .onDisappear { if controls { state.stop() } }
        .onChange(of: state.nearEdits) { if controls { state.drawAhead() } }
        // Arrow keys, a clicker or the Next button: say which page is showing.
        .onChange(of: state.pageID) { _, id in
            if controls, id != nil { AccessibilityNotification.Announcement("Page \(state.index + 1) of \(state.pages.count)").post() }
        }
    }
    /// Split out of `body`: one expression was too slow for the type checker.
    private func pageWithLaser(_ page: PageInfo, _ editor: EditorState) -> some View {
        ZStack {
            ReadOnlyPage(page: page, document: editor.document, ready: state.picture(of: page)).id(page.id)
                .allowsHitTesting(false)
            TimelineView(.animation(minimumInterval: 1.0 / 30, paused: state.samples.isEmpty)) { timeline in
                Canvas { context, canvasSize in
                    let points = LaserTrail.visible(state.samples, at: timeline.date.timeIntervalSinceReferenceDate, fade: state.fade)
                    for sample in points {
                        let position = CGPoint(x: sample.point.x * canvasSize.width, y: sample.point.y * canvasSize.height)
                        context.fill(Path(ellipseIn: CGRect(x: position.x - 5, y: position.y - 5, width: 10, height: 10)), with: .color(.red.opacity(sample.alpha)))
                        context.fill(Path(ellipseIn: CGRect(x: position.x - 2, y: position.y - 2, width: 4, height: 4)), with: .color(.white.opacity(sample.alpha)))
                    }
                }
            }.allowsHitTesting(false)
        }
    }
    private func done() {
        finish()
        #if os(macOS)
        state.stop(); dismissWindow(id: "presentation")
        #endif
    }
}

private extension View {
    /// The dark capsule behind a group of presentation controls.
    func presentationPill(opacity: Double = 0.75) -> some View {
        padding(.horizontal, 14).padding(.vertical, 4).background(.black.opacity(opacity), in: Capsule())
    }
}

/// An iPhone has no room for the words; VoiceOver still says them.
private struct PresentationLabelStyle: LabelStyle {
    let iconOnly: Bool
    func makeBody(configuration: Configuration) -> some View {
        if iconOnly { configuration.icon } else { HStack(spacing: 6) { configuration.icon; configuration.title } }
    }
}

#if os(iOS)
import UIKit

/// UIKit supplies a noninteractive secondary scene when an external screen connects. It gets a window only
/// while a presentation runs; with no window the system mirrors the device as usual.
final class ExternalDisplaySceneDelegate: UIResponder, UIWindowSceneDelegate {
    static weak var presentation: PresentationState?
    private static weak var connected: ExternalDisplaySceneDelegate?
    private weak var scene: UIWindowScene?
    var window: UIWindow?
    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
        guard let scene = scene as? UIWindowScene else { return }
        self.scene = scene
        Self.connected = self
        update()
    }
    func sceneDidDisconnect(_ scene: UIScene) {
        window = nil; self.scene = nil
        Self.presentation?.externalConnected = false
    }
    /// Presentation start and stop: attach or drop the external window.
    static func refresh() { connected?.update() }
    // ponytail: mirroring returning after stop() drops the window is unverified on a real display; check before shipping.
    private func update() {
        guard let state = Self.presentation else { return }
        let presenting = state.editor != nil && scene != nil
        state.externalConnected = presenting
        if presenting, window == nil, let scene {
            let window = UIWindow(windowScene: scene)
            window.rootViewController = UIHostingController(rootView: PresentationView(state: state, controls: false))
            window.isHidden = false
            self.window = window
        } else if !presenting {
            window?.isHidden = true
            window = nil
        }
    }
}
#else
import AppKit

struct PresentationFullScreenWindow: NSViewRepresentable {
    /// The window can stay behind a presentation, so the next one starts in the same view.
    let presenting: Bool
    func makeNSView(context: Context) -> FullScreenView { FullScreenView() }
    func updateNSView(_ view: FullScreenView, context: Context) { view.presenting = presenting }

    final class FullScreenView: NSView {
        var presenting = false {
            didSet {
                guard presenting != oldValue else { return }
                filling?.cancel(); filling = nil
                filled = false
                fillScreen()
            }
        }
        /// Once for each presentation: leaving full screen by hand is left alone.
        private var filled = false
        private var filling: Task<Void, Never>?
        private var observers: [any NSObjectProtocol] = []

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            for observer in observers { NotificationCenter.default.removeObserver(observer) }
            observers = []
            guard let window else { return }
            observers = [
                NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification, object: window, queue: nil) { [weak self] _ in
                    MainActor.assumeIsolated { self?.fillScreen() }
                },
                NotificationCenter.default.addObserver(forName: NSWindow.willEnterFullScreenNotification, object: window, queue: nil) { [weak self] _ in
                    MainActor.assumeIsolated { self?.filled = true }
                }
            ]
            fillScreen()
        }
        private func fillScreen() {
            // Next turn, and only once it is on screen. While a window is still opening, macOS can ignore the request without
            // a word, so ask again until it has begun.
            // Never twice at once: a second request would turn it off again.
            guard presenting, !filled, filling == nil else { return }
            filling = Task { @MainActor [weak self] in
                for pause in [0, 1, 1.5, 2] {
                    try? await Task.sleep(for: .seconds(pause))
                    guard !Task.isCancelled, let self else { return }
                    guard !filled else { break }
                    guard let window, window.isVisible else { continue }
                    if window.styleMask.contains(.fullScreen) { filled = true; break }
                    // A single window isn't always allowed a full screen of its own.
                    window.collectionBehavior.subtract([.fullScreenNone, .fullScreenAuxiliary])
                    window.collectionBehavior.insert(.fullScreenPrimary)
                    window.toggleFullScreen(nil)
                }
                // One second after the last request at the earliest.
                try? await Task.sleep(for: .seconds(1))
                if !Task.isCancelled { self?.filling = nil }
            }
        }
    }
}
#endif
