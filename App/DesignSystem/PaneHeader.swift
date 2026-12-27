import MarginCore
import SwiftUI

/// Figma: V3.5/PaneHeader `117:1059` (Active `117:1025`, Inactive `117:1042`), used by N12 `136:40723` and
/// M5 `129:2970`. A 160 × 36 floating capsule at the top of a split pane: type icon, the document title and
/// the pane's "…" menu. Active = `surface/raised` with a 1.5 pt `v35/pane/active-edge` ring and a semibold
/// title; inactive = canvas-coloured, so no capsule shows, and a regular secondary title. The document content is never dimmed, and
/// state is never by colour alone (shape + weight + the pane's 2 pt active edge say it too).
struct MPaneHeader<MenuContent: View>: View {
    let title: String
    let pdf: Bool
    let isActive: Bool
    /// Accessibility identifier prefix, e.g. "paneHeader_left"; the menu button is "<prefix>_menu".
    var identifier = ""
    var kindName = "Notebook"
    @ViewBuilder let menu: () -> MenuContent
    @Environment(\.mMetrics) private var metrics
    @Environment(\.mStroke) private var stroke

    // Figma draws a 160 pt capsule. Longer titles grow it up to 300 pt (so a long document name never
    // truncates to an unreadable stub in a split pane) and truncate past the cap.
    var body: some View {
        ViewThatFits(in: .horizontal) {
            capsule.fixedSize(horizontal: true, vertical: false)
            capsule
        }
        .frame(maxWidth: 300)
        .mTypeRole(.toolbar)   // the space above page 1 is fixed
    }

    private var capsule: some View {
        let mac = metrics.isMac
        return HStack(spacing: 8) {
            MDocIcon(pdf: pdf, size: mac ? 14 : 16)
                .foregroundStyle(isActive ? DS.token.textPrimary : DS.token.textSecondary)
            Text(title)
                .mText(isActive ? .calloutMedium : .callout)
                .foregroundStyle(isActive ? DS.token.textPrimary : DS.token.textSecondary)
                .lineLimit(1).truncationMode(.tail)
                .accessibilityHidden(true)
            MMenu { menu() } label: {
                Image(systemName: "ellipsis").font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(isActive ? DS.token.textPrimary : DS.token.textSecondary)
                    .frame(width: 32, height: 32)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .mHitOutset()
            .accessibilityLabel("\(title) pane menu")
            .accessibilityIdentifier(identifier.isEmpty ? "" : "\(identifier)_menu")
        }
        .padding(.leading, 12).padding(.trailing, 2)
        .frame(minWidth: 160, minHeight: 36, alignment: .leading)
        .background {
            if isActive {
                RoundedRectangle(cornerRadius: 10).fill(DS.token.surfaceRaised)
                    .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(DS.token.paneActiveEdge, lineWidth: stroke.toolRingWidth))
                    .shadow(color: .black.opacity(0.10), radius: 2.5, y: 2)
            } else {
                // Invisible on the canvas, as drawn; keeps the name readable once a page scrolls under it.
                RoundedRectangle(cornerRadius: 10).fill(DS.token.surfaceCanvas)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(title), \(kindName), \(isActive ? "active pane" : "inactive pane")")
        .accessibilityValue(isActive ? "active pane" : "inactive pane")
        .accessibilityIdentifier(identifier)
        .accessibilityAddTraits(isActive ? .isSelected : [])
    }
}
