import MarginCore
import SwiftUI

/// Figma R2b "Customize Home": a list of items with switches; drag to reorder. Home and the sidebar use it.
struct ToggleListPopover<Item: RawRepresentable & Hashable & Identifiable>: View where Item.RawValue == String {
    let title: String
    let message: String
    let order: [Item]
    let enabled: Set<Item>
    let name: (Item) -> String
    /// A few words under the name: when the item isn't there although it is on.
    var note: (Item) -> String? = { _ in nil }
    /// The popover's identifier, and what its switches' identifiers start with.
    let identifier: String
    let itemIdentifier: String
    /// Back to how it came; nil while nothing was changed.
    let reset: (() -> Void)?
    let save: (_ order: [Item], _ enabled: Set<Item>) -> Void

    @Environment(\.mPhoneLayout) private var phoneLayout

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).mText(.headlineSmall).foregroundStyle(DS.token.textPrimary)
                Text(message).mText(.caption).foregroundStyle(DS.token.textSecondary).fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 16).padding(.top, 15).padding(.bottom, 10)
            ForEach(Array(order.enumerated()), id: \.element) { index, item in
                HStack(spacing: 10) {
                    MGripDots().frame(width: 14).accessibilityHidden(true)
                    Toggle(isOn: Binding(get: { enabled.contains(item) }, set: { on in
                        save(order, on ? enabled.union([item]) : enabled.subtracting([item]))
                    })) {
                        VStack(alignment: .leading, spacing: 0) {
                            Text(name(item)).mText(.body).foregroundStyle(enabled.contains(item) ? DS.token.textPrimary : DS.token.textSecondary)
                            if let note = note(item) { Text(note).mText(.caption).foregroundStyle(DS.token.textSecondary) }
                        }
                    }
                    .tint(.green)   // Figma: the system switch green
                    .accessibilityIdentifier("\(itemIdentifier)_\(item.rawValue)")
                }
                .padding(.horizontal, 16).frame(minHeight: 44)
                .padding(.top, 1)
                .overlay(alignment: .top) { DS.token.borderSeparator.frame(height: 1) }
                .contentShape(Rectangle())
                // Drag a row between two others to reorder; VoiceOver gets Move Up / Move Down.
                .draggable(item.rawValue) { MDragLabel(title: name(item)) }
                .reorderDrop(at: index, along: .vertical) { dragged, gap in
                    if let moved = Item(rawValue: dragged) { move(moved, toGap: gap) }
                }
                .accessibilityAction(named: "Move Up") { move(item, toGap: index - 1) }
                .accessibilityAction(named: "Move Down") { move(item, toGap: index + 2) }
            }
            Button("Reset to Default") { reset?() }.buttonStyle(.mPlain).disabled(reset == nil)
                .accessibilityIdentifier("\(identifier)Reset")
                .padding(.horizontal, 16).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .overlay(alignment: .top) { DS.token.borderSeparator.frame(height: 1) }
        }
        .padding(.bottom, 8)
        .frame(width: MPlatformMetrics.current.isMac || phoneLayout ? 280 : 320)
        .accessibilityElement(children: .contain).accessibilityIdentifier(identifier)
        .presentationBackground(DS.token.surfaceRaised)
        .presentationCompactAdaptation(.popover)
    }

    /// `gap`: the item lands before the one that is there now; `order.count` is the end.
    private func move(_ item: Item, toGap gap: Int) {
        var moved = order
        guard let from = order.firstIndex(of: item), (0...order.count).contains(gap) else { return }
        moved.move(fromOffsets: [from], toOffset: gap)
        if moved != order { save(moved, enabled) }
    }
}
