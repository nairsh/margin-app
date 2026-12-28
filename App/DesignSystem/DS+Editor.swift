import MarginCore
import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Editor surfaces: page navigator, document search, add/share/more/tab popovers, canvas (ref 079–090, 122, 147, 182).
/// Only values and components that the shared token files don't have; nothing here reaches into storage.
extension DS.metric {
    /// Gap between pages in the canvas (ref 122: about 6–8 pt).
    static let pageGap: CGFloat = 6
    static let navigatorHeader: CGFloat = 33
    static let navigatorHeaderTop: CGFloat = 8
    static let navigatorInset: CGFloat = 12
    /// Page cell (ref 182): 123 × 184 at x12 and x153.
    static let thumbnailCell = CGSize(width: 123, height: 184)
    static let thumbnailPitch: CGFloat = 141
    static let thumbnailPage = CGSize(width: 103, height: 134)
    /// Thumbnail inset inside its 123 × 184 cell, row gap (rows pitch 203) and gap under the pill (ref 182 AX: pill y54, cells y100).
    static let thumbnailInset = CGSize(width: 10, height: 4)
    static let thumbnailRowSpacing: CGFloat = 19
    static let navigatorTabsTop: CGFloat = 13
    /// Page preview beside a search hit (ref 090).
    static let searchThumbnail: CGFloat = 64
    static let navigatorGridTop: CGFloat = 10
    /// Search sidebar: field 27 pt, Notes / Outlines selector 22 pt (ref 089).
    static let sidebarSearchField: CGFloat = 27
    static let addPagePanelWidth: CGFloat = 301
    static let sharePanelWidth: CGFloat = 262
    static let morePanelWidth: CGFloat = 251
    static let recentTemplate = CGSize(width: 75, height: 98)
    /// Template sheet: shelf cells 90 × 117 (ref 086 AX), the preview beside the Size / Color rows.
    static let shelfCell = CGSize(width: 90, height: 117)
    static let templatePreview = CGSize(width: 100, height: 132)
    static let infoRow: CGFloat = 38
    /// Add-page rows: "More from Templates…" 40, the others 42 (ref 085).
    static let templateRow: CGFloat = 40
    static let compactRow: CGFloat = 34
}

extension DS.shadow {
    /// Page edge on the canvas (ref 122/180).
    static let page = DS.Shadow(opacity: 0.18, blur: 2.5, y: 1)
}

// MARK: - Sidebar parts

/// 33 pt header: "…" menu leading, centred title, close trailing (ref 079: frames [15,92,27,33] and [245,92,27,33]).
struct DSSidebarHeader<MenuContent: View>: View {
    let title: String
    let close: () -> Void
    var closeLabel = "Close sidebar"
    @ViewBuilder var menu: () -> MenuContent
    var body: some View {
        ZStack {
            Text(title).mText(.headlineSmall).foregroundStyle(DS.token.textPrimary).lineLimit(1)
                .mTypeRole(.toolbar)   // between the header's two buttons
                .accessibilityAddTraits(.isHeader)
            HStack {
                MMenu(content: menu) {
                    Image(systemName: "ellipsis").font(.system(size: DS.metric.smallGlyph, weight: .semibold))
                        .foregroundStyle(DS.token.textPrimary).frame(width: DS.metric.smallToolbar.width, height: DS.metric.toolbar.height)
                }.buttonStyle(.plain).fixedSize()
                    .accessibilityLabel("Sidebar options").accessibilityIdentifier("sidebarMoreButton")
                    .mHitOutset()
                Spacer()
                DSToolbarIconButton(symbol: "xmark", label: closeLabel, small: true, action: close)
                    .accessibilityIdentifier("sidebarCloseButton")
            }
        }.padding(.horizontal, 15).frame(height: DS.metric.navigatorHeader)
    }
}

/// Dashed "New" page cell (ref 182).
struct DSNewPageCell: View {
    var action: () -> Void
    var body: some View {
        Button(action: action) {
            RoundedRectangle(cornerRadius: DS.radius.xsCell)
                .strokeBorder(DS.token.accentFill, style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                .overlay { Image(systemName: "plus").font(.system(size: DS.metric.glyph)).foregroundStyle(DS.token.accentFill) }
                .frame(width: DS.metric.thumbnailPage.width, height: DS.metric.thumbnailPage.height).contentShape(Rectangle())
                .accessibilityHidden(true)   // the button's own label below
        }.buttonStyle(.plain).accessibilityLabel("New page").mHitOutset()
    }
}

extension DS.radius {
    static let xsCell: CGFloat = 4
}

/// The "n / m" page pill under the page (Figma 2004:2) in the iPhone layout. `label` is what VoiceOver reads.
struct DSPageCapsule: View {
    let text: String
    let label: String
    let identifier: String
    /// Shows the pages.
    let action: () -> Void
    var body: some View {
        // A plain text element for VoiceOver: on macOS a label set by modifier stayed stale after the page changed.
        Text(text).font(DS.workspace.pill).monospacedDigit().foregroundStyle(DS.token.textPrimary)
            .padding(.horizontal, 10).frame(height: 22)
            .background(Capsule().fill(DS.token.surfacePaper))
            .overlay(Capsule().strokeBorder(DS.token.borderSubtle))
            .accessibilityRepresentation { Text(label).accessibilityIdentifier(identifier).accessibilityAction(named: "Show pages", action) }
            .mHitOutset()
            .onTapGesture(perform: action)
    }
}

/// Transient zoom capsule beside the page capsule. Pressing it returns to fit-page.
/// `shown` fades the colours, not the view, so its place in the accessibility tree stays.
struct DSZoomCapsule: View {
    let text: String
    var shown = true
    var reset: () -> Void
    var body: some View {
        Button(action: reset) {
            Text(text).font(DS.workspace.pill).monospacedDigit().foregroundStyle(shown ? DS.token.textPrimary : Color.clear)
                .padding(.horizontal, 10).frame(height: 22)
                .background(Capsule().fill(shown ? DS.token.surfacePaper : Color.clear))
                .overlay(Capsule().strokeBorder(shown ? DS.token.borderSubtle : Color.clear)).contentShape(Capsule())
        }.buttonStyle(.plain).allowsHitTesting(shown).mHitOutset()   // 22 pt capsule: 44 pt hit region on iPad
            .accessibilityLabel(EditorZoom.wholeTitle).accessibilityValue(text).accessibilityIdentifier("fitWidthButton")
            .accessibilityHidden(!shown)
    }
}

// MARK: - Popover parts

/// A grouped card of rows with inset hairlines between them (ref 085/087/088).
struct DSRowGroup<Content: View>: View {
    var heading: String?
    @ViewBuilder var content: () -> Content
    var body: some View {
        VStack(alignment: .leading, spacing: DS.space.xs) {
            if let heading {
                Text(heading).mText(.macBodyEmphasised).foregroundStyle(DS.token.textSecondary).padding(.horizontal, DS.space.md)
                    .accessibilityAddTraits(.isHeader)
            }
            DSGroupedCard {
                Group(subviews: content()) { children in
                    ForEach(Array(children.enumerated()), id: \.offset) { index, child in
                        child
                        // Hairline inset to line up with the row titles.
                        if index < children.count - 1 { DSSeparator().padding(.leading, DS.space.md + DS.metric.sidebarGlyph + DS.space.sm) }
                    }
                }
            }
        }
    }
}

/// A pressable popover row with a trailing chevron or value and an optional destructive tone (ref 088).
struct DSActionRow: View {
    let title: String
    var symbol: String?
    var value: String?
    var chevron = false
    var destructive = false
    var disabled = false
    /// Row height: 34 in ref 088, 42 in ref 085.
    var height = DS.metric.compactRow
    var action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: DS.space.sm) {
                if let symbol {
                    Image(systemName: symbol).font(.system(size: DS.metric.smallGlyph)).frame(width: DS.metric.sidebarGlyph)
                        .accessibilityHidden(true)
                }
                Text(title).mText(.macBody)
                Spacer(minLength: DS.space.sm)
                if let value { Text(value).mText(.macBody).foregroundStyle(DS.token.textSecondary) }
                if chevron { Image(systemName: "chevron.right").mText(.macCaption).foregroundStyle(DS.token.textSecondary).accessibilityHidden(true) }
            }
            .foregroundStyle(destructive ? DS.token.accentRed : DS.token.textPrimary)
            .padding(.horizontal, DS.space.md).frame(maxWidth: .infinity, minHeight: height, alignment: .leading)
            .contentShape(Rectangle())
        }.buttonStyle(DSRowPressStyle()).disabled(disabled).opacity(disabled ? DS.metric.disabledOpacity : 1)
            .accessibilityLabel(label)
    }

    /// "Title, value" as one element; decorative icons and the chevron are hidden.
    private var label: String {
        guard let value, !value.isEmpty else { return title }
        return "\(title), \(value)"
    }
}

private struct DSRowPressStyle: ButtonStyle {
    @State private var hovered = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(configuration.isPressed ? DS.token.controlActive : hovered ? DS.token.controlHover : .clear)
            .onHover { hovered = $0 }
    }
}

/// Panel chrome without a title bar of its own: the popover shows the title inside (ref 085/087/088 headers).
struct DSPopoverSurface<Content: View>: View {
    let title: String
    var width: CGFloat
    @ViewBuilder var content: () -> Content
    var body: some View {
        VStack(spacing: DS.space.sm) {
            Text(title).mText(.macBodyEmphasised).frame(maxWidth: .infinity).frame(height: DS.metric.header - DS.space.sm)
                .accessibilityAddTraits(.isHeader)
            content().padding(.horizontal, DS.metric.panelInset)
        }.padding(.bottom, DS.metric.panelInset).foregroundStyle(DS.token.textPrimary)
            .frame(width: width).background(DS.token.surfaceWindow)
    }
}
