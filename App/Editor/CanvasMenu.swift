import MarginCore
import SwiftUI

/// A point on a page, in page points.
struct CanvasPlace: Equatable {
    let pageID: UUID
    let point: CGPoint
}

/// The menu a finger held on the page opens: what can be put there. The next touch on the page closes it.
struct CanvasMenu: View {
    let page: PageInfo
    let place: CanvasPlace
    let editor: EditorState
    let session: AppSession
    let scale: CGFloat
    @State private var size = CGSize.zero
    @State private var visibleCanvas: CGRect?
    @Environment(\.insertImageMenu) private var insertImageMenu

    var body: some View {
        let pageRect = CGRect(x: 0, y: 0, width: page.size.width * scale, height: page.size.height * scale)
        let visible = visibleCanvas.map { $0.intersection(pageRect) }.flatMap { $0.isEmpty ? nil : $0 } ?? pageRect
        // Clear of the finger that asked for it.
        let finger = CGRect(x: place.point.x * scale, y: place.point.y * scale, width: 0, height: 0).insetBy(dx: -12, dy: -12)
        let origin = MenuPlacement.place(menu: size, selection: finger, visible: visible).origin
        MEditMenu(items: items, identifierPrefix: "canvasMenu")
            .fixedSize()
            .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
            .offset(x: origin.x, y: origin.y)
            .opacity(size == .zero ? 0 : 1)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Page menu")
            .accessibilityIdentifier("canvasMenu")
            .frame(width: pageRect.width, height: pageRect.height, alignment: .topLeading)
            .onGeometryChange(for: CGRect?.self) { $0.bounds(of: .scrollView) } action: { visibleCanvas = $0 }
    }

    private var items: [MEditMenu.Item] {
        var items: [MEditMenu.Item] = []
        if editor.canPaste {
            items.append(.init(id: "paste", title: "Paste") { [editor, session, place] in
                editor.canvasMenu = nil
                editor.paste(at: place, in: session)
            })
        }
        items.append(.init(id: "text", title: "Text Box") { [editor, place] in editor.openTextBox(at: place) })
        if let insertImageMenu {
            items.append(.init(id: "image", title: "Image", menu: { [editor, place] in
                AnyView(insertImageMenu.items(place) { action in
                    action()
                    editor.canvasMenu = nil
                })
            }, showsTitle: true))
        }
        return items
    }
}

extension EditorState {
    /// Something copied here or in another app. Asks only what kind of thing it is, so iPadOS shows no paste question.
    var canPaste: Bool {
        #if os(iOS)
        !clipboard.isEmpty || UIPasteboard.general.hasImages || UIPasteboard.general.hasStrings
        #else
        !clipboard.isEmpty || ImageImport.clipboardData != nil || NSPasteboard.general.string(forType: .string) != nil
        #endif
    }

    /// Pastes with its middle at the place: ink and boxes from Margin, or an image or words from another app.
    func paste(at place: CanvasPlace, in session: AppSession) {
        let own = !clipboard.isEmpty && clipboardChangeCount == ImageImport.clipboardChangeCount
        if !own, let data = ImageImport.clipboardData {
            Task { await insertImage(data, on: place.pageID, at: place.point, in: session) }
        } else if !own, let text = Self.clipboardText, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            guard commitText(), var box = newTextBox(at: place) else { return }
            box.text = text
            box.frame.size.height = PageRenderer.fittingHeight(box)
            if let page = page(place.pageID) { box.frame.origin.y = max(0, min(box.frame.minY, page.size.height - box.frame.height)) }
            apply(.add([.text(box)]), pageID: place.pageID)
        } else if commitText() {
            paste(into: place.pageID, at: place.point)
        }
    }
    private static var clipboardText: String? {
        #if os(iOS)
        UIPasteboard.general.string
        #else
        NSPasteboard.general.string(forType: .string)
        #endif
    }

    /// An empty box with its corner at the place, inside the page.
    func newTextBox(at place: CanvasPlace) -> TextElement? {
        guard let page = page(place.pageID) else { return nil }
        let options = self[options: .text]
        let x = min(max(0, place.point.x), page.size.width - 230), y = min(max(0, place.point.y), page.size.height - 130)
        return TextElement(frame: CGRect(x: x, y: y, width: 230, height: 100), text: "", fontSize: options.fontSize, color: options.color)
    }
    /// Chooses the text tool and opens a new box there.
    func openTextBox(at place: CanvasPlace) {
        selectTool(.text)
        canvasMenu = nil
        guard tool == .text, commitText(), let box = newTextBox(at: place) else { return }
        textPageID = place.pageID
        textDraft = box
        textOriginal = nil
    }
}
