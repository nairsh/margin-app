// Figma: EditMenu `83:102829` (items EditMenuItem `83:102808`)
import SwiftUI

/// Figma: EditMenu `83:102829`. The touch-style edit menu above a selection: one row of commands on
/// `surface/raised` (12 pt radius, `border/subtle` edge, Elevation/Popover), divided by 1 × 20 hairlines.
/// An item is a 44 pt row of Body/Medium text; a `menu` item (the component spec's "›") opens a
/// menu with the rest. With a pointer the same commands show as a vertical context menu (the callers add it).
struct MEditMenu: View {
    struct Item: Identifiable {
        /// Identifier suffix: the control is `<identifierPrefix>_<id>`.
        let id: String
        let title: String
        var destructive = false
        var action: (() -> Void)? = nil
        /// Non-nil: the item is a menu (drawn as "›"), not a button.
        var menu: (() -> AnyView)? = nil
        /// A menu with its title before a small arrow, not the "›" alone.
        var showsTitle = false
    }

    let items: [Item]
    /// Accessibility identifier prefix for the items, e.g. "lassoAction".
    var identifierPrefix = "editMenuItem"

    var body: some View {
        HStack(spacing: 0) {
            ForEach(items) { item in
                if item.id != items.first?.id {
                    Rectangle().fill(DS.token.borderSubtle)
                        .frame(width: 1, height: 20)
                        .accessibilityHidden(true)
                }
                control(item)
            }
        }
        .background(DS.token.surfaceRaised, in: RoundedRectangle(cornerRadius: DS.radius.card))
        .overlay(RoundedRectangle(cornerRadius: DS.radius.card).strokeBorder(DS.token.borderSubtle))
        .mElevation(.popover)
        .fixedSize()
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder private func control(_ item: Item) -> some View {
        if let menu = item.menu {
            MMenu { menu() } label: {
                HStack(spacing: 4) {
                    if item.showsTitle { Text(item.title).mText(.bodyMedium) }
                    Image(systemName: item.showsTitle ? "chevron.down" : "chevron.forward")
                        .font(.system(size: item.showsTitle ? 10 : 13, weight: .semibold))
                        .frame(width: 14)
                }
                .modifier(MEditMenuLabel())
            }
            .buttonStyle(MPressStyle())
            .accessibilityLabel(item.title)
            .accessibilityHint("Shows more actions")
            .accessibilityIdentifier("\(identifierPrefix)_\(item.id)")
        } else {
            Button { item.action?() } label: {
                Text(item.title)
                    .mText(.bodyMedium)
                    .modifier(MEditMenuLabel())
            }
            .buttonStyle(MPressStyle())
            .accessibilityLabel(item.title)
            .accessibilityIdentifier("\(identifierPrefix)_\(item.id)")
        }
    }
}

/// The shared item metrics: 14 pt sides, at least 44 pt tall, `text/primary`. The minimum width keeps the touch
/// target at least 44 × 44 pt on iPad even where a narrow item (the "›" menu is 42 pt wide) is smaller.
private struct MEditMenuLabel: ViewModifier {
    @Environment(\.mMetrics) private var metrics

    func body(content: Content) -> some View {
        content
            .foregroundStyle(DS.token.textPrimary)
            .padding(.horizontal, 14)
            .frame(minWidth: metrics.hitTarget, minHeight: 44)
            .contentShape(Rectangle())
    }
}
