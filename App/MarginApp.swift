import MarginCloud
import MarginCore
import SwiftUI

@main
struct MarginApp: App {
    @State private var shared = SharedLibrary()
    init() {
        #if DEBUG && os(iOS)
        // Keep simulator automation deterministic when opening system menus. Recordings show what people see.
        if TestHooks.current.reset, !TestHooks.current.animations { UIView.setAnimationsEnabled(false) }
        #endif
        #if os(iOS)
        TileLayoutGuard.install()
        DiagKeys.install()
        _ = TextFocus.shared   // from the first field on
        _ = WindowTheme.shared   // before the first window
        MTextStyle.applyToNavigationBars()
        AutomaticBackup.register(shared)
        #endif
        #if os(macOS)
        // The app has its own tabs. In full screen macOS would make a new window a tab of its own kind, whose bar covers
        // the header.
        NSWindow.allowsAutomaticWindowTabbing = false
        #endif
        #if DEBUG && os(iOS)
        if TestHooks.current.secondWindow { SecondWindowTest.listen() }
        if TestHooks.current.tileLayout { TileLayoutTest.start() }
        #endif
    }
    #if os(macOS)
    @NSApplicationDelegateAdaptor(MarginAppDelegate.self) private var appDelegate
    #endif
    var body: some Scene {
        WindowGroup(id: "margin") {
            MarginScene(shared: shared)
                #if os(macOS)
                .onAppear { appDelegate.shared = shared }
                #endif
        }
        #if os(macOS)
        .commands { MarginCommands(); TextFormattingCommands() }
        #endif
        #if os(macOS)
        Settings { MacSettings(shared: shared).mAccessibilityMetrics().tint(DS.token.accentBlue).marginTheme() }
        Window("Presentation", id: "presentation") {
            PresentationView(state: shared.presentation, controls: true) { shared.presentation.stop() }
                .background(PresentationFullScreenWindow(presenting: shared.presentation.editor != nil))
        }
        .windowStyle(.hiddenTitleBar)
        // Only Present opens it; never bring back an empty black window at launch.
        .defaultLaunchBehavior(.suppressed)
        .restorationBehavior(.disabled)
        #endif
    }
}

#if os(macOS)
private struct MacSettings: View {
    let shared: SharedLibrary
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        ScrollView {
            SettingsStack(shared: shared) {
                guard !shared.openTour() else { return }
                shared.tourIsWanted = true
                openWindow(id: "margin")
            }
            .padding(24)
        }
        .background(DS.token.surfaceWindow).frame(width: 560).frame(minHeight: 560)
    }
}
#endif

private extension View {
    /// Light, dark or the system's, as chosen in Settings.
    func marginTheme() -> some View { modifier(MarginTheme()) }
}

private struct MarginTheme: ViewModifier {
    @AppStorage(Prefs.theme) private var theme

    func body(content: Content) -> some View {
        let scheme = TestHooks.current.colorScheme ?? theme.colorScheme
        #if os(macOS)
        // The whole app: a window's own preference leaves out Settings, sheets that are open, and going back to the system's.
        content.onChange(of: scheme, initial: true) {
            NSApp.appearance = scheme.flatMap { NSAppearance(named: $0 == .dark ? .darkAqua : .aqua) }
        }
        #else
        content.preferredColorScheme(scheme).onChange(of: theme) { WindowTheme.shared.update() }
        #endif
    }
}

/// Windows own navigation; the library and edits to the same notebook are shared.
private struct MarginScene: View {
    @State private var session: AppSession
    @State private var errors: WindowErrors
    /// Files from other apps, until the library is loaded.
    @State private var opened: [URL] = []
    /// A backup that is overdue or lacks something is mentioned once per launch and window.
    @State private var saidBackupProblem = false
    @Environment(\.scenePhase) private var scenePhase
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var fitsPadWorkspace = false
    /// The window's size class; a UI test can make the app narrow inside a full-screen window (`TestWidth`).
    private var windowSizeClass: UserInterfaceSizeClass? {
        #if DEBUG
        if testIsNarrow { return .compact }
        #endif
        return sizeClass
    }
    #endif
    #if DEBUG
    @State private var testIsNarrow = false
    #endif

    init(shared: SharedLibrary) {
        let session = AppSession(shared: shared)
        _session = State(initialValue: session)
        _errors = State(initialValue: WindowErrors(session: session))
    }

    var body: some View {
        Group {
            #if DEBUG
            switch TestHooks.current.screenshotState {
            case "controls": ControlsGallery()
            default: sceneContent.memoryWarningTest(session.shared).modifier(TestWidth(isSwitched: $testIsNarrow))
            }
            #else
            sceneContent
            #endif
        }
        // Above the library's own toasts.
        .mToast(session.libraryNotice, bottom: 76) { session.libraryNotice = nil }
        .mAccessibilityMetrics()
        .mMeasuresWidthClass()
        #if os(iOS)
        // iPadOS reports compact even at B1's 660 pt. The narrow layouts are for smaller windows.
        .onGeometryChange(for: Bool.self) { $0.size.width >= WidthClass.workspaceMinimum } action: {
            fitsPadWorkspace = UIDevice.current.userInterfaceIdiom == .pad && $0
        }
        .toggleStyle(.marginSwitch)
        #endif
        .tint(DS.token.accentBlue)
        .marginTheme()
        #if DEBUG && os(macOS)
        .background(ScreenshotWindow(ready: session.shared.isLoaded && session.errorMessage == nil))
        #endif
        #if os(macOS)
        .focusedSceneValue(\.marginSession, session)
        #endif
        .task {
            session.load()
            #if os(macOS)
            if session.shared.tourIsWanted { session.shared.tourIsWanted = false; session.openTour() }
            #endif
        }
        // "Open in Margin". At a cold launch the file is here before the library is.
        .onOpenURL { opened.append($0) }
        #if os(macOS)
        .handlesExternalEvents(preferring: ["*"], allowing: ["*"])   // in this window, not a new one for each file
        #endif
        .onChange(of: session.shared.isLoaded && !opened.isEmpty) { _, ready in
            guard ready else { return }
            session.imports.open(opened)
            opened = []
        }
        .onChange(of: session.shared.isLoaded) { backUp() }
        // Next turn of the main queue: by then this update is laid out and handed to the screen.
        .onChange(of: session.shared.isLoaded) { DispatchQueue.main.async { [launch = session.shared.launch] in launch?.end() } }
        // A new sync problem is only an icon change; say it. Here, not in SyncIndicator: the library's indicator is
        // gone while a notebook is open, and a narrow editor shows its indicator only once there is an error.
        // Watches only the problem, so pending-change counts don't redraw the whole scene on every stroke.
        .onChange(of: session.shared.sync?.problem) { _, new in
            if let new, scenePhase == .active { AccessibilityNotification.Announcement(SyncStatus.error(new).message).post() }
        }
        .onChange(of: session.library.contentVersion) { _, _ in
            session.pruneTabs()
            session.shared.search.refresh(session.library)
            session.shared.sync?.schedule()
        }
        .onChange(of: session.waitingIsBusy) { _, busy in if busy == false { session.pruneTabs() } }
        #if os(iOS)
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
            session.handleMemoryWarning()
        }
        #endif
        #if os(iOS)
        // On the Mac ⌘N is a menu command, and the library makes the notebook itself.
        .sheet(isPresented: Bindable(session).newNotebook, onDismiss: { session.openCreatedNotebook() }) {
            NewDocumentSheet(session: session, folderID: nil) { session.newNotebook = false }.newDocumentPresentation().windowSheet()
        }
        .background {
            // With a sheet open, a second one would wait behind it and pop up when it closes.
            Button("New notebook") { if errors.sheets.isEmpty { session.newNotebook = true } }
                .keyboardShortcut("n", modifiers: .command).hidden()
        }
        #endif
        .background { SessionWindowReader(place: session.window) }
        .windowErrors(errors)
        .environment(\.mPhoneLayout, isPhoneLayout)   // for the sheets above too
        .onChange(of: scenePhase) { _, phase in
            // Cards fall due as time passes, and the daily backup too.
            if phase == .active { session.shared.refreshDue(); backUp() }
            #if os(iOS)
            if phase == .background { session.shared.backup.scheduleNext() }
            #endif
            // Inactive includes transient system overlays. Leave text boxes open, but save their text and the rest already:
            // in the app switcher this can be the last chance before the user swipes the app away.
            if phase == .inactive {
                for editor in [session.editor, session.inactiveSplitEditor] { editor?.saveOpenText() }
                Task { await session.shared.savers.saveAll() }
            }
            if phase == .background {
                // Both split panes hold edits (and either may be recording), so both are saved.
                let editors = [session.editor, session.inactiveSplitEditor].compactMap { $0 }
                #if os(iOS)
                let time = BackgroundTime("Save notebook")
                // A lecture goes on recording, as on the Mac: the audio background mode keeps the app running until the
                // recording ends (THE-65). Playback pauses, so nothing else does.
                for editor in editors { editor.audio.pause() }
                #endif
                for editor in editors where editor.commitText() { editor.document.checkpoint() }
                Task {
                    for editor in editors { await editor.saveNow() }
                    // Other notebooks that couldn't be saved yet, such as a tab closed while the disk was full.
                    await session.shared.savers.saveAll()
                    #if os(iOS)
                    time.end()
                    #endif
                }
            }
        }
    }

    /// Not in the first seconds: opening and drawing come first. Says so when nothing has worked for a week.
    private func backUp() {
        guard session.shared.isLoaded else { return }
        let backup = session.shared.backup
        Task {
            try? await Task.sleep(for: .seconds(10))
            await backup.runIfDue()?.value
            guard backup.isOn, !saidBackupProblem else { return }
            let problem = BackupSchedule.isOverdue(backup.status) ? "Margin hasn’t been able to back up your documents for a week."
                : !backup.status.problems.isEmpty ? "Something is missing from your last backup." : nil
            guard let problem else { return }
            saidBackupProblem = true
            session.show(problem + " See \(SettingsSection.sync.title(session.shared)) in Settings.", about: UUID())
        }
    }

    /// The workspace's narrow layouts (`\.mPhoneLayout`).
    private var isPhoneLayout: Bool {
        #if os(macOS)
        false
        #else
        // A large iPhone in landscape too, although its size class is regular.
        UIDevice.current.userInterfaceIdiom != .pad || windowSizeClass == .compact && !fitsPadWorkspace
        #endif
    }

    /// The workspace (LibraryView) hosts the sidebar, tabs and the open notebook.
    private var sceneContent: some View {
        // T1: the tag editor (Figma 137:65577) is drawn over the whole window, above the iPad status bar:
        // a sheet over the split view would be sized to this SplitView's detail column on iPad.
        LibraryView(session: session).tagEditorHost(session)
            #if os(iOS)
            .environment(\.horizontalSizeClass, isPhoneLayout ? windowSizeClass : .regular)
            #endif
    }
}

#if os(iOS)
/// Time from iOS to finish a save after the app leaves the screen. When iOS wants it back before the save is done it
/// must be given back at once, or iOS kills the app. The save is then only paused: it goes on when the app returns.
/// If the app is ended instead, each file is either the old or the new one, and `NotebookWriter` writes them in an
/// order that leaves a readable notebook at every step.
@MainActor
final class BackgroundTime {
    private var id = UIBackgroundTaskIdentifier.invalid

    init(_ name: String) {
        id = UIApplication.shared.beginBackgroundTask(withName: name) { self.end() }
    }
    func end() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}
#endif

#if os(macOS)
private final class MarginAppDelegate: NSObject, NSApplicationDelegate {
    weak var shared: SharedLibrary?
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        NotificationCenter.default.post(name: .marginFinishPendingClick, object: nil)
        do { try shared?.saveBeforeTermination(); return .terminateNow }
        catch { sender.presentError(error); return .terminateCancel }
    }
}
#endif
