import SwiftUI

extension View {
    /// Apple Pencil double-tap and squeeze do what the user chose in the iPad's Settings (THE-100).
    @ViewBuilder func pencilGestures(_ editor: EditorState, isActive: Bool) -> some View {
        #if os(iOS)
        modifier(PencilGestures(editor: editor, isActive: isActive))
        #else
        self
        #endif
    }

    /// On a toolbar: a squeeze opens or closes the pop-up of the selected tool. Nothing shows for a tool that has no button there.
    func showsRequestedToolOptions(_ editor: EditorState, in shown: Binding<EditorTool?>) -> some View {
        onChange(of: editor.toolOptionsRequest) { _, request in
            guard request != nil else { return }
            editor.toolOptionsRequest = nil
            shown.wrappedValue = shown.wrappedValue == nil ? editor.tool : nil
        }
        // The Pencil can switch tools under an open pop-up, whose controls would then set the new tool's options.
        .onChange(of: editor.tool) { shown.wrappedValue = nil }
    }
}

#if os(iOS)
private struct PencilGestures: ViewModifier {
    let editor: EditorState
    /// False for the split pane that isn't active.
    let isActive: Bool
    @Environment(\.preferredPencilDoubleTapAction) private var doubleTap
    @Environment(\.preferredPencilSqueezeAction) private var squeeze
    @Environment(\.windowErrors) private var windowErrors

    func body(content: Content) -> some View {
        content
            .onPencilDoubleTap { _ in run(doubleTap) }
            .onPencilSqueeze { if case .ended = $0 { run(squeeze) } }
            #if DEBUG
            .onAppear { if TestHooks.current.pencilGestures { listenForTest() } }
            #endif
    }

    private func run(_ action: PencilPreferredAction) {
        // Not under an open sheet, and not halfway through a stroke: a firm grip can count as a squeeze.
        guard isActive, !editor.isDrawing, windowErrors?.sheets.isEmpty != false else { return }
        switch action {
        case .switchEraser: if editor.tool == .eraser { goBack() } else { withAnimation(DS.motion.quick) { editor.selectTool(.eraser) } }
        case .switchPrevious: goBack()
        case .showColorPalette, .showInkAttributes, .showContextualPalette: editor.toolOptionsRequest = UUID()
        default: break   // off, or a shortcut that iPadOS runs itself
        }
    }

    private func goBack() {
        withAnimation(DS.motion.quick) { editor.goBack(to: editor.previousTool) }
    }

    #if DEBUG
    /// `-MarginPencilGesturesTest`: XCTest has no Pencil, so the test posts the action.
    private func listenForTest() {
        Self.runForTest = run
        for name in ["switchEraser", "switchPrevious", "showContextualPalette"] {
            CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), nil, { _, _, name, _, _ in
                let name = name?.rawValue as String?
                DispatchQueue.main.async {
                    switch name {
                    case "com.nairsh.margin.test.pencil.switchEraser": PencilGestures.runForTest?(.switchEraser)
                    case "com.nairsh.margin.test.pencil.switchPrevious": PencilGestures.runForTest?(.switchPrevious)
                    default: PencilGestures.runForTest?(.showContextualPalette)
                    }
                }
            }, "com.nairsh.margin.test.pencil.\(name)" as CFString, nil, .deliverImmediately)
        }
    }
    @MainActor private static var runForTest: ((PencilPreferredAction) -> Void)?
    #endif
}
#endif
