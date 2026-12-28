// Figma: ActionBar `81:4542`
import SwiftUI

/// Figma: ActionBar `81:4542` (T3a). A floating `surface/raised` bar with Elevation/Popover, radius 16: one column
/// per action, a 20 pt symbol over a Caption label. The destructive action is `accent/red`.
struct MActionBar: View {
    struct Item: Identifiable {
        let id: String
        let title: String
        let symbol: String
        var destructive = false
        var enabled = true
        /// A plain action, or a menu (Tag).
        var action: (() -> Void)?
        var menu: (() -> AnyView)?
    }

    let items: [Item]

    var body: some View {
        HStack(spacing: 4) {
            ForEach(items) { item in
                Group {
                    if let menu = item.menu {
                        MMenu { menu() } label: { label(item) }.buttonStyle(MPressStyle())
                    } else {
                        Button { item.action?() } label: { label(item) }.buttonStyle(MPressStyle())
                    }
                }
                .disabled(!item.enabled)
                .accessibilityLabel(item.title)
                .accessibilityHint(item.menu == nil ? "" : "Shows a menu")
                .accessibilityIdentifier("actionBar_\(item.id)")
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(DS.token.surfaceRaised, in: RoundedRectangle(cornerRadius: DS.radius.popover))
        .overlay(RoundedRectangle(cornerRadius: DS.radius.popover).strokeBorder(DS.token.borderSubtle))
        .mElevation(.popover)
        .accessibilityElement(children: .contain)
    }

    private func label(_ item: Item) -> some View {
        let color = !item.enabled ? DS.token.textTertiary : item.destructive ? DS.token.accentRed : DS.token.textPrimary
        return VStack(spacing: 3) {
            Image(systemName: item.symbol).font(.system(size: 18, weight: .regular)).frame(height: 22)
                .accessibilityHidden(true)
            // The icon is hidden from VoiceOver; the caption stays visible but the label comes from `accessibilityLabel`.
            Text(item.title).mText(.caption).lineLimit(1)
                .accessibilityHidden(true)
        }
        .foregroundStyle(color)
        .opacity(item.enabled ? 1 : disabledOpacity)
        .frame(minWidth: 56, minHeight: 44)
        .padding(.horizontal, 4)
        .contentShape(Rectangle())
    }
}

/// T3a selection badge on a DocCard or row: an empty ring, or `accent/blue` with a white check.
struct MSelectBadge: View {
    let selected: Bool
    var body: some View {
        ZStack {
            if selected {
                Circle().fill(DS.token.accentBlue)
                Image(systemName: "checkmark").font(.system(size: 12, weight: .bold)).foregroundStyle(DS.token.textOnAccent)
            } else {
                Circle().fill(DS.token.surfaceRaised.opacity(0.85))
                Circle().strokeBorder(DS.token.textTertiary, lineWidth: 1.5)
            }
        }
        .frame(width: 24, height: 24)
        .accessibilityHidden(true)
    }
}
