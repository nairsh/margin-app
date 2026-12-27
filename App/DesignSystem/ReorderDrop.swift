import MarginCore
import SwiftUI
import UniformTypeIdentifiers

extension View {
    /// Dragging to reorder (THE-149): a blue line shows where the dragged item (a `.draggable` string) will land. Over
    /// the first half of this row that is before it, over the second half after it. Give the `.draggable` an
    /// `MDragLabel` as its preview: a whole row covers the line. Dropping *into* something (`folderDrop`) shows no line.
    /// The line is on the edge of this view: with room between the rows, make it padding of the rows, half on each side,
    /// so that a drop between two rows counts too.
    /// - Parameters:
    ///   - axis: the direction the list runs in.
    ///   - move: gets the insertion gap, an index into the order as it is now (`PageArrangement`).
    func reorderDrop(at index: Int, along axis: Axis, move: @escaping @MainActor (_ dragged: String, _ gap: Int) -> Void) -> some View {
        modifier(ReorderDrop(index: index, axis: axis, move: move))
    }
}

/// What is under the finger while an item is dragged to reorder.
struct MDragLabel: View {
    let title: String
    var body: some View {
        Text(title).mText(.body).foregroundStyle(DS.token.textPrimary)
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(DS.token.surfaceRaised, in: RoundedRectangle(cornerRadius: DS.radius.button))
    }
}

private struct ReorderDrop: ViewModifier, DropDelegate {
    let index: Int
    let axis: Axis
    let move: @MainActor (String, Int) -> Void
    @State private var size = CGSize.zero
    /// The half a drag is over; nil when none is.
    @State private var trailingHalf: Bool?
    private static let thickness: CGFloat = 4   // Figma T5 `139:75694`

    func body(content: Content) -> some View {
        content
            .contentShape(Rectangle())
            .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
            .overlay(alignment: alignment) {
                if let trailingHalf {
                    let shift = Self.thickness / 2 * (trailingHalf ? 1 : -1)
                    Capsule().fill(DS.token.accentBlue)
                        .frame(width: axis == .horizontal ? Self.thickness : nil, height: axis == .vertical ? Self.thickness : nil)
                        .offset(x: axis == .horizontal ? shift : 0, y: axis == .vertical ? shift : 0)
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
            }
            .onDrop(of: [.plainText], delegate: self)
            .zIndex(trailingHalf == nil ? 0 : 1)   // over the next row
    }

    private var alignment: Alignment {
        switch axis {
        case .vertical: trailingHalf == true ? .bottom : .top
        case .horizontal: trailingHalf == true ? .trailing : .leading
        }
    }

    private func half(_ info: DropInfo) -> Bool {
        axis == .vertical ? info.location.y > size.height / 2 : info.location.x > size.width / 2
    }

    func dropEntered(info: DropInfo) { trailingHalf = half(info) }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        let now = half(info)
        if trailingHalf != now { trailingHalf = now }
        #if os(iOS)
        return DropProposal(operation: .move)   // no green "+": nothing is added
        #else
        return nil
        #endif
    }

    func dropExited(info: DropInfo) { trailingHalf = nil }

    func performDrop(info: DropInfo) -> Bool {
        let gap = PageArrangement.dropGap(onto: index, trailingHalf: trailingHalf ?? half(info))   // where the line was
        trailingHalf = nil
        guard let item = info.itemProviders(for: [.plainText]).first else { return false }
        _ = item.loadTransferable(type: String.self) { [move] result in
            guard case .success(let dragged) = result else { return }
            Task { @MainActor in move(dragged, gap) }
        }
        return true
    }
}
