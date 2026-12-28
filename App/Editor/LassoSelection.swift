// Figma: ✓ 3.5·N3 "Lasso selection" `135:12699` — Selection `135:12711`, Handle `135:12712`,
// Selection menu `135:12716` (EditMenu `83:102829`), toolbar Selection actions (`135:13629` tools group).
import MarginCore
import SwiftUI

/// Where the selection shows and takes touches, in view points of the page: a box, or for one straight line an outline that
/// hugs it at any angle and zoom, with a finger-sized touch area around it (THE-150).
@MainActor
struct SelectionOutline {
    let path: Path
    let touchArea: Path
    /// The line's ends; nil for a box.
    private(set) var line: (start: CGPoint, end: CGPoint)?
    /// From the line to its outline.
    private(set) var radius: CGFloat = 0

    /// `moved`: the drag or resize in progress, in page points.
    init(of editor: EditorState, scale: CGFloat, moved: CGAffineTransform = .identity) {
        let toView = moved.concatenating(CGAffineTransform(scaleX: scale, y: scale))
        // A tapped line keeps its outline when it is made very short.
        if editor.selection.count == 1, case .stroke(let stroke)? = editor.selection.first,
           let ends = LineTap.ends(of: stroke, minLength: editor.showsLineToolbar ? 1 : LineTap.shortest) {
            let line = (start: ends.start.applying(toView), end: ends.end.applying(toView))
            radius = CGFloat(stroke.width) * scale / 2 + 6
            path = Self.capsule(line, radius: radius)
            touchArea = Self.capsule(line, radius: max(22, radius))
            self.line = line
        } else {
            var box = editor.paddedSelectionBounds.applying(toView)
            box.size = CGSize(width: max(20, box.width), height: max(20, box.height))
            path = Path(roundedRect: box, cornerRadius: DS.radius.row)
            touchArea = Path(box)
        }
    }

    /// Everything within `radius` of the line.
    private static func capsule(_ line: (start: CGPoint, end: CGPoint), radius: CGFloat) -> Path {
        let dx = line.end.x - line.start.x, dy = line.end.y - line.start.y
        return Path(roundedRect: CGRect(x: -radius, y: -radius, width: hypot(dx, dy) + 2 * radius, height: 2 * radius), cornerRadius: radius, style: .circular)
            .applying(CGAffineTransform(translationX: line.start.x, y: line.start.y).rotated(by: atan2(dy, dx)))
    }
}

extension EditorState {
    /// The box around the selection, in page points: 5 pt clear of ink and words (a link made from it uses the same padding,
    /// ADR-019), and on the edges of one image.
    var paddedSelectionBounds: CGRect {
        if selection.count == 1, case .image? = selection.first { return selectionBounds }
        return selectionBounds.insetBy(dx: -5, dy: -5)
    }
}

/// N3's selection chrome on the page:
/// the dashed `accent/blue` box (8 pt radius, 8 % fill), four corner handles (12 pt, raised surface with an
/// accent ring — drag one to resize around the opposite corner), drag inside to move, and the EditMenu centred
/// above the box (Copy · Cut · Delete · Convert to text · › More). The rest of the actions live in More and,
/// while the lasso is active, labelled in the toolbar (`SelectionToolbarActions`). Every edit is one undo step.
struct LassoSelectionOverlay: View {
    let page: PageInfo
    @Bindable var editor: EditorState
    let session: AppSession
    let scale: CGFloat
    @Binding var reflow: ReflowState?
    @Environment(\.mPhoneLayout) private var phoneLayout
    /// The drag in progress; the canvas draws the selection where it is now (`SelectionDrag`).
    @Binding var lift: SelectionLift?
    /// The EditMenu's measured size and the part of this page the scroll view shows (overlay space).
    @State private var menuSize = CGSize.zero
    @State private var visibleCanvas: CGRect?

    /// A corner of the selection box; the opposite one anchors the resize.
    enum Corner: String, CaseIterable {
        case topLeft, topRight, bottomLeft, bottomRight
        var label: String {
            switch self {
            case .topLeft: "top left"; case .topRight: "top right"
            case .bottomLeft: "bottom left"; case .bottomRight: "bottom right"
            }
        }
        var opposite: Corner {
            switch self {
            case .topLeft: .bottomRight; case .topRight: .bottomLeft
            case .bottomLeft: .topRight; case .bottomRight: .topLeft
            }
        }
        func point(in rect: CGRect) -> CGPoint {
            switch self {
            case .topLeft: CGPoint(x: rect.minX, y: rect.minY)
            case .topRight: CGPoint(x: rect.maxX, y: rect.minY)
            case .bottomLeft: CGPoint(x: rect.minX, y: rect.maxY)
            case .bottomRight: CGPoint(x: rect.maxX, y: rect.maxY)
            }
        }
    }

    private var bounds: CGRect { editor.paddedSelectionBounds }

    var body: some View {
        // Moved or resized with the finger. Let go, the selection already has the change.
        let moved = lift.flatMap { $0.landsAt == nil ? $0.transform : nil } ?? .identity
        let dragged = lift.map { $0.landsAt == nil } ?? false
        let outline = SelectionOutline(of: editor, scale: scale, moved: moved)
        ZStack(alignment: .topLeading) {
            // Over a tapped line the pen in hand goes on writing, so this lets it through and the canvas moves the line
            // with a finger (`PlatformCanvas.fingerDrag`). The lasso, in any hand, moves and resizes it here.
            let movable = !editor.showsLineToolbar || editor.tool == .lasso
            box(outline).allowsHitTesting(movable)
            let handles = movable ? handles(outline) : []
            let size = handles.isEmpty ? .zero : bounds.size
            ForEach(handles, id: \.id) { handle($0, size: size) }
            // A line's handles reach past its ends: the menu keeps off them too.
            menu(outline.line == nil ? outline.path.boundingRect : handles.reduce(outline.path.boundingRect) {
                $0.union(CGRect(x: $1.centre.x - 22, y: $1.centre.y - 22, width: 44, height: 44))
            })
                // It would run along under the finger, over what is being placed.
                .opacity(dragged ? 0 : 1).allowsHitTesting(!dragged)
        }
        .frame(width: page.size.width * scale, height: page.size.height * scale, alignment: .topLeading)
        .onGeometryChange(for: CGRect?.self) { $0.bounds(of: .scrollView) } action: { visibleCanvas = $0 }
    }

    // MARK: The box (drag inside to move)

    private func box(_ outline: SelectionOutline) -> some View {
        let frame = outline.touchArea.boundingRect
        let path = outline.path.offsetBy(dx: -frame.minX, dy: -frame.minY)
        return path
            .fill(DS.token.accentBlue.opacity(0.08))
            .overlay(path.stroke(DS.token.accentBlue, style: StrokeStyle(lineWidth: 1.5, dash: [7, 5])))
            .frame(width: frame.width, height: frame.height)
            .contentShape(outline.touchArea.offsetBy(dx: -frame.minX, dy: -frame.minY))
            .modifier(SelectionDrag(editor: editor, pageID: page.id, lift: $lift, transform: { value in
                CGAffineTransform(translationX: value.translation.width / scale, y: value.translation.height / scale)
            }, commit: { move(dx: $0.tx, dy: $0.ty) }))
            .offset(x: frame.minX, y: frame.minY)
            .accessibilityElement(children: .ignore)
            .accessibilityIdentifier("selectionBox")
            .accessibilityLabel(editor.selection.count == 1 ? "Selection, 1 item" : "Selection, \(editor.selection.count) items")
            .accessibilityValue(TestHooks.current.debugValues ? bounds.coordinateDescription : "")
            .accessibilityHint("Drag to move")
            // VoiceOver: moving is a drag with no menu path; nudge the selection with the actions (5 pt a step).
            .accessibilityActions {
                Button("Move right") { move(dx: 5, dy: 0) }
                Button("Move left") { move(dx: -5, dy: 0) }
                Button("Move down") { move(dx: 0, dy: 5) }
                Button("Move up") { move(dx: 0, dy: -5) }
            }
        #if os(macOS)
            .contextMenu { selectionCommands }
        #endif
    }

    private func move(dx: CGFloat, dy: CGFloat) {
        editor.moveSelection(dx: dx, dy: dy)
        session.activateSplitPane(of: editor)
    }
    private func resize(by factor: CGFloat, around anchor: CGPoint) {
        editor.resizeSelection(by: factor, around: anchor)
        session.activateSplitPane(of: editor)
    }

    // MARK: Handles (drag to resize)

    /// At a box's corners, or at a line's ends.
    private struct Handle {
        let id: String, label: String
        /// The point it drags and the one that stays, in page points as saved.
        let point: CGPoint, anchor: CGPoint
        /// The middle of its touch area as it shows now, and from there to the dot, in view points.
        let centre: CGPoint
        var dot = CGSize.zero
    }

    private func handles(_ outline: SelectionOutline) -> [Handle] {
        guard let line = outline.line, case .stroke(let stroke)? = editor.selection.first, let ends = LineTap.ends(of: stroke, minLength: 0) else {
            let moved = lift.flatMap { $0.landsAt == nil ? $0.transform : nil } ?? .identity
            let bounds = bounds   // walks all of the selection
            return Corner.allCases.map {
                let point = $0.point(in: bounds)
                return Handle(id: $0.rawValue, label: "Resize selection from \($0.label) corner", point: point, anchor: $0.opposite.point(in: bounds),
                              centre: point.applying(moved).applying(CGAffineTransform(scaleX: scale, y: scale)))
            }
        }
        // The dot sits on the outline, its touch area beyond the end: all of the line, however short, is there to move it.
        // At the page's edge the touch area stays half on the page.
        let length = max(hypot(line.end.x - line.start.x, line.end.y - line.start.y), 0.01)
        func handle(_ id: String, at end: CGPoint, from other: CGPoint, point: CGPoint, anchor: CGPoint) -> Handle {
            let out = CGPoint(x: (end.x - other.x) / length, y: (end.y - other.y) / length), reach = max(22, outline.radius)
            let centre = CGPoint(x: min(max(0, end.x + out.x * reach), page.size.width * scale), y: min(max(0, end.y + out.y * reach), page.size.height * scale))
            return Handle(id: id, label: "Resize line from its \(id)", point: point, anchor: anchor, centre: centre,
                          dot: CGSize(width: out.x * (outline.radius - reach), height: out.y * (outline.radius - reach)))
        }
        return [handle("start", at: line.start, from: line.end, point: ends.start, anchor: ends.end),
                handle("end", at: line.end, from: line.start, point: ends.end, anchor: ends.start)]
    }

    /// `size`: the selection's, in page points.
    private func handle(_ handle: Handle, size: CGSize) -> some View {
        let start = handle.point, anchor = handle.anchor
        return Circle()
            .fill(DS.token.surfaceRaised)
            .overlay(Circle().strokeBorder(DS.token.accentBlue, lineWidth: 1.5))
            .frame(width: 12, height: 12)
            .offset(handle.dot)
            .padding(16)   // 44 pt hit region around the 12 pt dot
            .contentShape(Rectangle())
            .modifier(SelectionDrag(editor: editor, pageID: page.id, lift: $lift, transform: { value in
                let dragged = CGPoint(x: start.x + value.translation.width / scale, y: start.y + value.translation.height / scale)
                return PageEditing.scaling(by: PageEditing.handleScale(corner: start, draggedTo: dragged, anchor: anchor), around: anchor)
            }, commit: { resize(by: $0.a, around: anchor) }))
            .offset(x: handle.centre.x - 22, y: handle.centre.y - 22)
            .accessibilityElement(children: .ignore)
            .accessibilityIdentifier("selectionHandle_\(handle.id)")
            .accessibilityLabel(handle.label)
            .accessibilityValue("\(Int((size.width * scale).rounded())) by \(Int((size.height * scale).rounded())) points")
            .accessibilityHint("Swipe up or down to resize")
            .accessibilityAdjustableAction { direction in
                // VoiceOver: the same resize in fixed steps, anchored like the drag.
                resize(by: direction == .increment ? 1.25 : 0.8, around: anchor)
            }
    }

    // MARK: The EditMenu above the box

    /// `selection`: the outline's bounds, in view points.
    private func menu(_ selection: CGRect) -> some View {
        var items = [
            MEditMenu.Item(id: "copy", title: "Copy") { [editor] in editor.clipboard = editor.selection },
            MEditMenu.Item(id: "cut", title: "Cut") { [editor] in editor.cutSelection() },
            MEditMenu.Item(id: "delete", title: "Delete", destructive: true) { [editor] in editor.deleteSelection() },
        ]
        let pageRect = CGRect(origin: .zero, size: CGSize(width: page.size.width * scale, height: page.size.height * scale))
        let visible = visibleCanvas.map { $0.intersection(pageRect) }.flatMap { $0.isNull || $0.isEmpty ? nil : $0 } ?? pageRect
        let narrow = phoneLayout && visible.width < 400   // no room for Convert (it is under "›" too), nor for large text
        if editor.selection.hasConvertibleInk, !narrow {
            items.append(MEditMenu.Item(id: "convert", title: "Convert to text") { [editor, selection = editor.selection, id = page.id] in
                editor.panel = .convertText(id, selection)
            })
        }
        items.append(MEditMenu.Item(id: "more", title: "More selection actions", menu: { AnyView(selectionCommands) }))
        // Measured menu, placed by MenuPlacement: above the box with an 8 pt gap (N3), else below, else inside the
        // visible part of the page, centred and clamped horizontally, so neither the page's clip nor zoom hides it.
        let origin = MenuPlacement.place(menu: menuSize, selection: selection, visible: visible).origin
        return Group {
            if editor.showsLineToolbar, case .stroke(let line)? = editor.selection.first { LineToolbar(editor: editor, stroke: line) }
            else { MEditMenu(items: items, identifierPrefix: "lassoAction").dynamicTypeSize(...(narrow ? DynamicTypeSize.large : .accessibility5)) }
        }
            .fixedSize()
            .onGeometryChange(for: CGSize.self) { $0.size } action: { menuSize = $0 }
            .offset(x: origin.x, y: origin.y)
            .opacity(menuSize == .zero ? 0 : 1)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Selection menu")
            .accessibilityIdentifier(editor.showsLineToolbar ? "lineToolbar" : "lassoMenu")
            // No accessibilitySortPriority on the box, handles or menu: it broke accessibility hit-testing
            // of the menu's buttons (LassoUITests near-full-page). Default order: box, handles, menu.
            // VoiceOver: the menu comes right after the selection it acts on, before the corner handles.
    }

    /// Every selection command, in the EditMenu spec's order (system commands, then Margin's): the on-canvas
    /// menu's "›", and the Mac's right-click menu. Submenus keep their pre-V3.5 ids (`reflowSelectionButton`,
    /// `askAISelectionButton`).
    @ViewBuilder private var selectionCommands: some View {
        Button("Copy") { editor.clipboard = editor.selection }
        Button("Cut") { editor.cutSelection() }
        Button("Paste") { editor.paste(into: page.id) }.disabled(editor.clipboard.isEmpty)
        Button("Delete") { editor.deleteSelection() }
        Divider()
        Button("Duplicate") { editor.duplicateSelection() }
        SelectionColourAndResize(editor: editor)
        MSubmenu("Move to Page") { MoveToPageItems(editor: editor) }
        Divider()
        SelectionActionItems(page: page, editor: editor, session: session, reflow: $reflow)
    }
}

/// Drags the selection (its box moves it, a corner resizes it). The gesture is read in window coordinates: the views it is
/// on move with it, and in their own coordinates every step moved the next one's zero point, so the box jumped between
/// two places (THE-136).
struct SelectionDrag: ViewModifier {
    let editor: EditorState
    let pageID: UUID
    @Binding var lift: SelectionLift?
    let transform: (DragGesture.Value) -> CGAffineTransform
    let commit: (CGAffineTransform) -> Void
    @GestureState private var dragging = false

    func body(content: Content) -> some View {
        content
            .gesture(DragGesture(coordinateSpace: .global)
                .updating($dragging) { _, state, _ in state = true }
                .onChanged { $lift.drag(editor.selection, by: transform($0)) }
                .onEnded { $lift.drop(by: transform($0), on: pageID, of: editor, commit: commit) })
            // A drag the system takes over (a second finger, a call) never ends: put the selection back.
            .onChange(of: dragging) { _, now in if !now { $lift.cancelDrag() } }
    }
}

/// The steps of a drag of the selection, for `SelectionDrag` and the canvas's finger.
@MainActor
extension Binding where Value == SelectionLift? {
    func drag(_ selection: [CanvasElement], by transform: CGAffineTransform) {
        // Undone, deleted or merged away under the finger: there is nothing left to show.
        guard !selection.isEmpty else { wrappedValue = nil; return }
        if wrappedValue?.landsAt != nil || wrappedValue?.elements != selection { wrappedValue = SelectionLift(selection) }
        wrappedValue?.transform = transform
    }
    func drop(by transform: CGAffineTransform, on pageID: UUID, of editor: EditorState, commit: (CGAffineTransform) -> Void) {
        let before = editor.document.pageRevision(for: pageID)
        commit(transform)
        let after = editor.document.pageRevision(for: pageID)
        if after == before { wrappedValue = nil } else { wrappedValue?.transform = transform; wrappedValue?.landsAt = after }
    }
    func cancelDrag() { if wrappedValue?.landsAt == nil { wrappedValue = nil } }
}

private extension [CanvasElement] {
    var strokes: [Stroke] { compactMap { if case .stroke(let stroke) = $0 { stroke } else { nil } } }
    /// Highlighter strokes aren't read as writing, so a highlight-only selection has nothing to convert.
    var hasConvertibleInk: Bool { strokes.contains { $0.tool != .highlighter } }
}

/// Margin's own actions for a selection, in the "›" menu.
struct SelectionActionItems: View {
    let page: PageInfo
    let editor: EditorState
    let session: AppSession
    @Binding var reflow: ReflowState?
    var body: some View {
        let bounds = editor.selectionBounds.insetBy(dx: -5, dy: -5)
        let strokes = editor.selection.strokes
        Button("Link to…", systemImage: "link") { editor.panel = .link(page.id, bounds) }
        if !strokes.isEmpty {
            Button("Reflow…", systemImage: "text.alignleft") { reflow = ReflowState(ids: editor.selection.map(\.id)) }
                .accessibilityIdentifier("reflowSelectionButton")
        }
        if editor.selection.hasConvertibleInk {
            Button("Convert to Text", systemImage: "character.cursor.ibeam") { editor.panel = .convertText(page.id, editor.selection) }
                .accessibilityIdentifier("convertToTextButton")
        }
        let highlights = Set(strokes.filter { $0.tool == .highlighter }.map(\.id))
        if !highlights.isEmpty {
            Button("Make Flashcards", systemImage: "rectangle.on.rectangle.angled") { editor.panel = .makeCards(page.id, highlights) }
        }
        if session.library.showsAI {
            Button("Ask AI", systemImage: "sparkles") {
                editor.askAI = .selection(notebookID: editor.document.notebook.id, pageID: page.id, rect: bounds)
            }.accessibilityIdentifier("askAISelectionButton")
        }
    }
}

struct SelectionColourAndResize: View {
    let editor: EditorState
    var body: some View {
        if editor.selectionTakesColor { MSubmenu("Color") { SelectionColourItems(editor: editor) } }
        MSubmenu("Resize") {
            Button("Smaller (80%)") { editor.resizeSelection(by: 0.8) }
            Button("Larger (125%)") { editor.resizeSelection(by: 1.25) }
        }
    }
}

private struct SelectionColourItems: View {
    let editor: EditorState
    var body: some View {
        ForEach(ColorRGBA.penPalette, id: \.self) { color in
            Button(color.name) { editor.recolorSelection(color) }
        }
    }
}

/// "Move to page ▸": the notebook's other pages, then New Page. Shared by the selection menu's More and
/// the toolbar's Move to page button.
struct MoveToPageItems: View {
    let editor: EditorState
    var body: some View {
        let pages = editor.document.notebook.pages
        ForEach(Array(pages.enumerated()), id: \.element.id) { index, page in
            if page.id != editor.selectionPageID {
                Button(page.bookmark.map { "Page \(index + 1) — \($0)" } ?? "Page \(index + 1)") {
                    editor.moveSelection(toPage: page.id)
                }
                .accessibilityIdentifier("moveToPage_\(index + 1)")
            }
        }
        Divider()
        Button("New Page") { editor.moveSelectionToNewPage() }
            .accessibilityIdentifier("moveToPage_new")
    }
}

/// N3's toolbar cluster while the lasso holds a selection (`135:13629`, "Selection actions"): the count,
/// then Colour, Duplicate and Move to page as labelled 36 pt actions (28 pt on the Mac), replacing the
/// dimmed quick colours and widths. The same commands are in the on-canvas menu's More, so a narrow bar
/// loses nothing.
struct SelectionToolbarActions: View {
    /// How much of the cluster fits. A narrow bar (iPad portrait, split view) drops the action titles so
    /// all three actions stay on screen instead of scrolling out of sight; VoiceOver still reads the names.
    enum Fit { case labelled, icons }

    @Bindable var editor: EditorState
    var fit: Fit = .labelled
    @Environment(\.mMetrics) private var metrics

    var body: some View {
        let mac = metrics.isMac
        HStack(spacing: mac ? 0 : 2) {
            Group {
                if fit == .labelled {
                    Text("\(editor.selection.count) selected")
                        .mText(mac ? .macCaption : .footnoteMedium)
                        .foregroundStyle(DS.token.textSecondary)
                        .padding(.leading, 6).padding(.trailing, 8)
                } else {
                    // Narrow bar: the count as a small badge, so all three actions fit.
                    Text("\(editor.selection.count)")
                        .mText(mac ? .macCaption : .footnoteMedium)
                        .foregroundStyle(DS.token.textSecondary)
                        .padding(.horizontal, 7).frame(minWidth: 22, minHeight: 22)
                        .background(DS.token.controlHover, in: Capsule())
                        .padding(.horizontal, 4)
                }
            }
            .lineLimit(1)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(editor.selection.count) selected")
            .accessibilityAddTraits(.isStaticText)
            .accessibilityIdentifier("lassoSelectionCount")
            MMenu { SelectionColourItems(editor: editor) } label: {
                actionLabel("Color", symbol: "paintpalette")
            }
            .buttonStyle(MPressStyle())
            .modifier(SelectionActionStyle())
            // The icon-only fit drops the visible titles; the labels below are always read.
            .accessibilityLabel("Color")
            .accessibilityHint("Recolors the selection")
            .accessibilityIdentifier("lassoToolbar_colour")
            Button { editor.duplicateSelection() } label: {
                actionLabel("Duplicate", symbol: "doc.on.doc")
            }
            .buttonStyle(MPressStyle())
            .modifier(SelectionActionStyle())
            .accessibilityLabel("Duplicate")
            .accessibilityIdentifier("lassoToolbar_duplicate")
            MMenu { MoveToPageItems(editor: editor) } label: {
                actionLabel("Move to page", symbol: "rectangle.portrait.and.arrow.right")
            }
            .buttonStyle(MPressStyle())
            .modifier(SelectionActionStyle())
            .accessibilityLabel("Move to page")
            .accessibilityHint("Moves the selection to another page")
            .accessibilityIdentifier("lassoToolbar_moveToPage")
        }
        .mTypeRole(.toolbar)
    }

    private func actionLabel(_ title: String, symbol: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: symbol).font(.system(size: metrics.isMac ? 13 : 16)).accessibilityHidden(true)
            if fit == .labelled {
                Text(title).mText(metrics.isMac ? .macBody : .callout).lineLimit(1).accessibilityHidden(true)
            }
        }
    }
}

/// The N3 action-row metrics: 36 pt (28 on Mac), 10/12 pt sides, 9 pt radius, `text/secondary`,
/// hover `control/hover`. `mHitOutset` keeps the 44 pt touch target without growing the row.
private struct SelectionActionStyle: ViewModifier {
    @State private var hovered = false
    @Environment(\.mMetrics) private var metrics
    @Environment(\.isEnabled) private var enabled

    func body(content: Content) -> some View {
        let mac = metrics.isMac
        content
            .foregroundStyle(DS.token.textSecondary)
            .padding(.leading, 10).padding(.trailing, 12)
            .frame(height: mac ? 28 : 36)
            .background(enabled && hovered ? DS.token.controlHover : .clear, in: RoundedRectangle(cornerRadius: mac ? 6 : 9))
            .contentShape(Rectangle())
            .onHover { hovered = $0 }
            .mHitOutset()
    }
}

/// The scroll view offers an unbounded width to its contents. Use its measured viewport minus the
/// tools and separator to choose between the two intrinsic action widths.
struct FittingSelectionToolbarActions: View {
    let editor: EditorState
    let remainingWidth: CGFloat

    var body: some View {
        ViewThatFits(in: .horizontal) {
            SelectionToolbarActions(editor: editor)
                .fixedSize(horizontal: true, vertical: false)
            SelectionToolbarActions(editor: editor, fit: .icons)
                .fixedSize(horizontal: true, vertical: false)
        }
        .frame(width: max(160, remainingWidth), alignment: .leading)
    }
}
