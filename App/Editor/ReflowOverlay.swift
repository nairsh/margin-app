import MarginCore
import SwiftUI

/// "Reflow…" on a lasso selection (ADR-020): finds the handwriting (OCR brought up to date first), then shows the
/// reflowed ink as a preview while the user picks a column width. Apply is one undo step.
struct ReflowState {
    /// The selection this reflow is for; a different selection closes it.
    let ids: [UUID]
    /// OCR word boxes on the page; nil while they are being read.
    var words: [CGRect]?
    var range: ClosedRange<CGFloat> = 0...1
    var width: CGFloat = 0
    /// nil = no handwriting recognised in the selection.
    var preview: [CanvasElement]?
}

struct ReflowOverlay: View {
    let page: PageInfo
    let editor: EditorState
    let session: AppSession
    let scale: CGFloat
    @Binding var state: ReflowState?

    var body: some View {
        if let current = state {
            let bounds = editor.selection.reduce(CGRect.null) { $0.union($1.bounds) }
            ZStack(alignment: .topLeading) {
                Color.clear.allowsHitTesting(false)
                if let preview = current.preview {
                    // Only as big as the selection and its preview (plus a margin), in page points: a canvas the size of
                    // the page would be about 16k x 22k px at 800 %, over what the GPU takes.
                    let area: CGRect = Self.previewArea(preview, selection: bounds, page: page.size)
                    if !area.isEmpty {
                        Canvas { ctx, _ in
                            ctx.scaleBy(x: scale, y: scale)
                            ctx.translateBy(x: -area.minX, y: -area.minY)
                            for element in preview {
                                switch element {
                                case .stroke(let s): ctx.fill(Path(StrokeGeometry.path(for: s)), with: .color(.blue.opacity(0.7)))
                                case .text, .image: ctx.stroke(Path(element.bounds), with: .color(.blue.opacity(0.7)), lineWidth: 1 / scale)
                                }
                            }
                        }
                        .frame(width: area.width * scale, height: area.height * scale)
                        .offset(x: area.minX * scale, y: area.minY * scale)
                        .allowsHitTesting(false).accessibilityHidden(true)
                    }
                }
            }
            // The system positions the popover inside the window, including when the page is zoomed,
            // scrolled or selected at an edge. A fixed offset within the page could hide the controls.
            // Anchored on the selection's top edge, above it: the preview flows down from there.
            .popover(isPresented: Binding(get: { state != nil }, set: { if !$0 { state = nil } }),
                     attachmentAnchor: .point(UnitPoint(x: min(1, max(0, bounds.midX / page.size.width)),
                                                       y: min(1, max(0, bounds.minY / page.size.height)))),
                     arrowEdge: .bottom) {
                panel(current)
                    .padding(16)
                    .frame(width: min(340, max(240, page.size.width * scale - 24)))
                    .presentationCompactAdaptation(.popover)
            }
            .task(id: current.ids) { await findWords() }
        }
    }

    /// The page area the preview canvas covers: the selection and the reflowed ink, 8 pt around them, cut to the page.
    /// Empty when none of it is on the page (or nothing is finite).
    static func previewArea(_ preview: [CanvasElement], selection: CGRect, page: PageSize) -> CGRect {
        var area: CGRect = selection
        for element in preview { area = area.union(element.bounds) }
        guard !area.isNull, area.minX.isFinite, area.minY.isFinite, area.maxX.isFinite, area.maxY.isFinite else { return .zero }
        let margin: CGFloat = 8
        let pageRect = CGRect(x: 0, y: 0, width: page.width, height: page.height)
        let cut: CGRect = area.insetBy(dx: -margin, dy: -margin).intersection(pageRect)
        return cut.isNull ? .zero : cut
    }

    @ViewBuilder private func panel(_ current: ReflowState) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if current.words == nil {
                ProgressView("Finding handwriting…")
                HStack { Spacer(); Button { state = nil } label: { Text("Cancel").tapTarget() } }
            } else if current.preview == nil {
                Text("No handwriting recognized here.").accessibilityIdentifier("reflowNoWords")
                HStack { Spacer(); Button { state = nil } label: { Text("Close").tapTarget() }.accessibilityIdentifier("reflowCloseButton") }
            } else {
                Text("Column width").mText(.callout)
                Slider(value: Binding(get: { state?.width ?? current.width }, set: { update(width: $0) }), in: current.range)
                    .frame(minHeight: 44)
                    .accessibilityLabel("Column width").accessibilityValue("\(Int(current.width)) points")
                    .accessibilityIdentifier("reflowWidthSlider")
                HStack {
                    Spacer()
                    Button { state = nil } label: { Text("Cancel").tapTarget() }.accessibilityIdentifier("reflowCancelButton")
                    Button { apply() } label: { Text("Apply").tapTarget() }.buttonStyle(.mPrimary).accessibilityIdentifier("reflowApplyButton")
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .contain).accessibilityIdentifier("reflowPanel")
    }

    /// Saves, lets search index the page (OCR runs only if the ink changed), then reads its handwriting words.
    private func findWords() async {
        guard state?.words == nil else { return }
        _ = await editor.saveNow()
        _ = await session.shared.search.currentIndex(session.library)
        let words = await session.shared.search.handwriting(notebookID: editor.document.notebook.id, pageID: page.id).map(\.rect)
        guard !Task.isCancelled, state != nil else { return }
        let bounds = editor.selection.reduce(CGRect.null) { $0.union($1.bounds) }
        // From the widest word to the page's right edge (less a small margin).
        let widest = words.filter { $0.intersects(bounds) && $0.width.isFinite }.map(\.width).max() ?? 40
        let lower = max(20, widest), upper = max(lower, page.size.width - bounds.minX - 24)
        state?.words = words
        state?.range = lower...upper
        update(width: min(max(bounds.width, lower), upper))
    }

    private func update(width: CGFloat) {
        guard let words = state?.words else { return }
        state?.width = width
        state?.preview = HandwritingReflow.reflow(editor.selection, words: words, width: width)
    }

    private func apply() {
        defer { state = nil }
        guard let current = state, let words = current.words,
              let result = HandwritingReflow.reflow(editor.selection, words: words, width: current.width) else { return }
        if editor.apply(.update(result), pageID: page.id) { editor.selection = result }
    }
}
