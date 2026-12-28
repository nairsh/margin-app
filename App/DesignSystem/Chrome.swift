import MarginCore
import SwiftUI

// V3.5 chrome pieces (phase 3 of docs/UI/implementation-plan.md): the toolbar divider, the document title menu and
// what the editor's toolbar needs from the workspace around it.

/// Figma: the 9 pt wide divider between toolbar groups (`117:747`): a 1 × 20 pt `border/separator` line, centred in
/// the 44 pt row.
struct MToolbarDivider: View {
    @Environment(\.mStroke) private var stroke

    var body: some View {
        Rectangle().fill(DS.token.borderSeparator).frame(width: stroke.hairlineWidth, height: 20)
            .frame(width: 9, height: 44)
            .accessibilityHidden(true)
    }
}

/// Figma: V3.5/TitleMenuButton `117:730`, Regular: type icon 16 · title (V3.5 iPad/Title) · chevron 14
/// (`text/secondary`, so it reads as a menu). No background; hover and pressed show `control/hover`. Compact keeps the
/// icon, a truncated title and the chevron.
private struct MTitleMenuLabel: View {
    let title: String
    let pdf: Bool
    @Environment(\.mWidthClass) private var widthClass
    @Environment(\.mPhoneLayout) private var phoneLayout   // the title takes the room its row has left
    var compact = false
    /// False drops the visible title (icon and chevron stay) so a narrow bar has room for the lasso actions.
    var showsTitle = true

    var body: some View {
        HStack(spacing: 6) {
            MDocIcon(pdf: pdf).foregroundStyle(DS.token.textSecondary)
            if showsTitle { Text(title).mText(.toolbarTitle).foregroundStyle(DS.token.textPrimary)
                .lineLimit(1).truncationMode(.tail)
                .frame(maxWidth: compact ? (phoneLayout ? 200 : widthClass == .compact ? 92 : 140) : 280, alignment: .leading).fixedSize(horizontal: !compact, vertical: false) }
            Image(systemName: "chevron.down").font(.system(size: 11, weight: .bold)).frame(width: 14, height: 14)
                .foregroundStyle(DS.token.textSecondary).accessibilityHidden(true)
        }
        .mTypeRole(.toolbar)   // one line in the 56 pt bar at every text size
        .padding(.leading, 8).padding(.trailing, 6)
        .frame(height: 44)
        .contentShape(RoundedRectangle(cornerRadius: DS.radius.tool))
    }
}

/// The document title menu (3.5-1c): the open document's commands in `CommandMenus.documentTitle` order, under a
/// header with its title and where it lives.
struct DocumentTitleMenu: View {
    let title: String
    let subtitle: String
    let pdf: Bool
    let handlers: CommandHandlers
    var compact = false
    var showsTitle = true
    @Environment(\.mMetrics) private var metrics

    var body: some View {
        MMenu {
            MMenuHeader(title: title, details: [subtitle])
            CommandMenuContent(layout: CommandMenus.documentTitle, handlers: handlers)
        } label: {
            if metrics.isMac {
                MMacTitleLabel(title: title, subtitle: subtitle, compact: compact)
            } else {
                MTitleMenuLabel(title: title, pdf: pdf, compact: compact, showsTitle: showsTitle)
            }
        }
        .buttonStyle(MTitleMenuStyle())
        .accessibilityShowsLargeContentViewer { Text(title) }   // the bar's text stops growing at XXXL
        .accessibilityLabel("\(title), document menu")
        .accessibilityIdentifier("documentTitleMenu")
    }
}

/// Figma: the Mac toolbar's title (V3.5/MacToolbar `119:1272`): title (Mac/Body Emphasised) and a 10 pt chevron over
/// the location and edit time (Mac/Caption, `text/secondary`). No type icon; the window title bar is the context.
private struct MMacTitleLabel: View {
    let title: String
    let subtitle: String
    var compact = false
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 4) {
                Text(title).mText(.macBodyEmphasised).foregroundStyle(DS.token.textPrimary).lineLimit(1).truncationMode(.tail)
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold)).frame(width: 10, height: 10)
                    .foregroundStyle(DS.token.textSecondary)
            }
            if !subtitle.isEmpty {
                Text(subtitle).mText(.macCaption).foregroundStyle(DS.token.textSecondary).lineLimit(1).truncationMode(.tail)
            }
        }
        .frame(maxWidth: compact ? 128 : 260, alignment: .leading)
        .padding(.horizontal, 6).padding(.vertical, 3)
        .contentShape(RoundedRectangle(cornerRadius: 6))
    }
}

private struct MTitleMenuStyle: ButtonStyle {
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(configuration.isPressed || hovered ? DS.token.controlHover : .clear,
                        in: RoundedRectangle(cornerRadius: MPlatformMetrics.current.isMac ? 6 : 9))
            .onHover { hovered = $0 }
    }
}

// MARK: - Workspace context for the editor

/// What the editor's toolbar needs from the workspace: the sidebar toggle, Home, and the library's commands for the
/// open document (its sheets live in the library). Set by the workspace.
struct WorkspaceChrome {
    var sidebarHidden: Bool
    var toggleSidebar: () -> Void
    /// Back to the library, and the name of the page it goes to ("Home", "Biology").
    var home: () -> Void
    var homeTitle: String
    /// B6: the iPad toolbar's sync status button; the workspace draws the menu, above the pages.
    var openSyncMenu: () -> Void
    var documentCommands: CommandHandlers
    /// Where the document lives ("Mathematik · Edited 14:02"), for the menu headers.
    var location: String
    /// 2+ open documents: the tabs show, and on the iPad (R1) the toolbar drops the title. The active tab's chevron
    /// opens the same menu.
    var showsTabs = false
    /// Mac: the tab row, which sits under the editor's toolbar. It takes the full document command table.
    var tabRow: ((CommandHandlers) -> AnyView)? = nil
}

extension EnvironmentValues {
    @Entry var workspaceChrome: WorkspaceChrome? = nil
}

// MARK: - Sidebar

/// How far each level of folders moves in.
private let mSidebarIndent: CGFloat = 16

/// Figma: V3.5/SidebarRow `118:1180`. A 44 pt band (28 on Mac) with a 34 pt pill inside: optional disclosure 14,
/// icon 18, label (V3.5 iPad/Navigation, Medium when selected) and a count. Nested folders indent the row by
/// `mSidebarIndent` per level. Selected = `control/active`, hover = `control/hover`.
struct MSidebarRow<Icon: View>: View {
    let title: String
    var count: Int? = nil
    var selected = false
    var level = 0
    /// nil: no disclosure. Otherwise the folder's expanded state; the chevron toggles it.
    var expanded: Binding<Bool>? = nil
    /// Keeps the chevron's room on a row that has none, so it lines up with its neighbours that do.
    var reservesDisclosure = false
    /// The chevron at the row's end, so its icon lines up with rows that don't open.
    var trailingChevron = false
    let action: () -> Void
    @ViewBuilder let icon: () -> Icon
    @Environment(\.mMetrics) private var metrics
    @Environment(\.mTypeMetrics) private var typeMetrics

    var body: some View {
        let mac = metrics.isMac
        let accessible = !mac && typeMetrics.usesListLayout
        let iconSize = mac ? 16 : CGFloat(typeMetrics.sidebarIconSize)
        let rowHeight = mac ? metrics.sidebarRow : CGFloat(typeMetrics.sidebarRowHeight)
        let titleStyle: MTextStyle = selected ? (mac ? .macBodyEmphasised : .navigationEmphasised) : (mac ? .macBody : .navigation)
        let titleFont = accessible
            ? Font.custom(MTextStyle.family, fixedSize: 31 + (rowHeight - 61) * 10 / 11)
            : titleStyle.font
        Button(action: action) {
            HStack(spacing: mac ? 6 : accessible ? 14 : 8) {
                if (expanded != nil || reservesDisclosure) && !trailingChevron { Color.clear.frame(width: mac ? 12 : 14, height: mac ? 12 : 14) }
                icon().frame(width: iconSize, height: iconSize).accessibilityHidden(true)
                Text(title).font(titleFont)
                    .foregroundStyle(DS.token.textPrimary).lineLimit(accessible ? nil : 1).truncationMode(.tail)
                    .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: accessible)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let count {
                    Text("\(count)").mText(mac ? .macCaption : .footnote).foregroundStyle(DS.token.textSecondary)
                }
            }
            .padding(.leading, (mac ? 6 : accessible ? 12 : 8) + CGFloat(level) * mSidebarIndent).padding(.trailing, (mac ? 8 : 10) + (trailingChevron && expanded != nil ? 26 : 0))
        }
        .buttonStyle(MSidebarRowStyle(selected: selected, rowHeight: rowHeight, accessible: accessible))
        .overlay(alignment: trailingChevron ? .trailing : .leading) {
            if let expanded {
                Button { expanded.wrappedValue.toggle() } label: {
                    Image(systemName: "chevron.right").font(.system(size: mac ? 9 : 11, weight: .semibold))
                        .foregroundStyle(DS.token.textSecondary)
                        .rotationEffect(.degrees(expanded.wrappedValue ? 90 : 0))
                        .frame(width: trailingChevron ? 36 : mac ? 20 : 30, height: rowHeight).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.leading, trailingChevron ? 0 : (mac ? 6 : 8) + CGFloat(level) * mSidebarIndent - (mac ? 4 : 8))
                // One element per row: the chevron is the row's Expand / Collapse action for VoiceOver.
                .accessibilityHidden(true)
            }
        }
        // VoiceOver reads the row from the button's own label (title and count), the icon and the disclosure
        // chevron are hidden. (With children ignored *and* every child hidden, iPad dropped the button's hit
        // points: the alert opened from a row became untappable; and a combined label read the text twice.)
        .accessibilityLabel(count.map { "\(title), \($0)" } ?? title)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityActions {
            if let expanded {
                Button(expanded.wrappedValue ? "Collapse" : "Expand") { expanded.wrappedValue.toggle() }
            }
        }
    }
}

private struct MSidebarRowStyle: ButtonStyle {
    let selected: Bool
    let rowHeight: CGFloat
    let accessible: Bool
    @State private var hovered = false
    @Environment(\.mMetrics) private var metrics

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: metrics.isMac ? 6 : accessible ? 12 : 9)
        configuration.label
            // At the accessibility sizes a long name takes more lines and the row grows with it (B4b: nothing is cut).
            .frame(minHeight: accessible ? rowHeight : nil)
            .frame(maxWidth: .infinity, maxHeight: accessible ? nil : .infinity, alignment: .leading)
            // `control/active` can hardly be told from the sidebar behind it: the open place has the accent's tint.
            .background(selected ? DS.token.controlSelected : configuration.isPressed ? DS.token.controlActive : hovered ? DS.token.controlHover : .clear,
                        in: shape)
            .mFocusRing(shape, inside: true)
            .padding(.vertical, metrics.isMac ? 2 : accessible ? 0 : 5)
            .frame(height: accessible ? nil : rowHeight)
            .contentShape(Rectangle())
            .onHover { hovered = $0 }
    }
}

/// The sidebar's section heading ("Folders", "Tags"): V3.5 iPad/Section, `text/secondary`, 10 pt above.
struct MSidebarSection: View {
    let title: String
    /// The heading has a button at its end: on iPad it is 44 pt high, so the button doesn't reach over the first row.
    var hasButton = false
    @Environment(\.mMetrics) private var metrics
    var body: some View {
        let tall = hasButton && !metrics.isMac
        Text(title).mText(metrics.isMac ? .macSection : .section).foregroundStyle(DS.token.textSecondary)
            .padding(.leading, metrics.isMac ? 6 : 8).padding(.top, tall ? 0 : 10).padding(.bottom, tall ? 0 : 2)
            .frame(maxWidth: .infinity, minHeight: tall ? metrics.hitTarget : nil, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
    }
}

/// The 18 pt folder glyph for sidebar rows (Figma FolderGlyph `20:2426`): the folder's colour inside a `text/primary`
/// outline, as the frames draw it, so a pale folder still stands out from the sidebar. Its symbol is on it, as on Home.
struct MFolderGlyph: View {
    let folder: Folder
    var size: CGFloat = 15
    var body: some View {
        MFolderGlyphShape().fill(WSFolderPalette.for(folder.color, id: folder.id).back.swiftUIColor)
            .overlay(MFolderGlyphShape().stroke(DS.token.textPrimary, style: StrokeStyle(lineWidth: size * 0.08, lineJoin: .round)))
            .overlay(alignment: .bottom) {
                // Black, not the palette's own glyph colour: at this size that can't be told from the folder.
                if let symbol = folder.symbol {
                    WSFolderGlyph(symbol: symbol, size: size * 0.58).foregroundStyle(ColorRGBA.black.swiftUIColor).padding(.bottom, size * 0.06)
                }
            }
            .frame(width: size, height: size * 0.85)
            .accessibilityHidden(true)
    }
}

/// The glyph's outline, 15 × 12.75 in Figma.
private struct MFolderGlyphShape: Shape {
    func path(in rect: CGRect) -> Path {
        let s = rect.width / 15
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: rect.minX + x * s, y: rect.minY + y * s) }
        var path = Path()
        path.move(to: p(1.5, 0))
        path.addLine(to: p(4.45, 0))
        path.addQuadCurve(to: p(5.7, 0.68), control: p(5.25, 0))
        path.addLine(to: p(6.3, 1.58))
        path.addQuadCurve(to: p(7.58, 2.25), control: p(6.75, 2.25))
        path.addLine(to: p(13.5, 2.25))
        path.addQuadCurve(to: p(15, 3.75), control: p(15, 2.25))
        path.addLine(to: p(15, 11.25))
        path.addQuadCurve(to: p(13.5, 12.75), control: p(15, 12.75))
        path.addLine(to: p(1.5, 12.75))
        path.addQuadCurve(to: p(0, 11.25), control: p(0, 12.75))
        path.addLine(to: p(0, 1.5))
        path.addQuadCurve(to: p(1.5, 0), control: p(0, 0))
        path.closeSubpath()
        return path
    }
}

// MARK: - Tabs

/// Figma: V3.5/Tab `118:1075`. iPad: 36 pt in a 44 pt touch area, radius 9, type icon 16 and title. Active: `surface/raised` with a
/// `border/subtle` edge and a small shadow, Medium title, a chevron that opens the document menu and a 32 pt close
/// target. Inactive: no surface, `text/secondary`; hover adds `control/hover` and the close button.
/// Mac (V3.5/MacTabStrip `119:1392`): 28 pt, radius 6, icon 14, 13 pt title, 20 pt close; no chevron, because the
/// toolbar's title already opens the document menu.
struct MTab<MenuContent: View>: View {
    let title: String
    let pdf: Bool
    let active: Bool
    var width: CGFloat = 200
    var identifier = ""
    var closeIdentifier = ""
    let select: () -> Void
    let close: () -> Void
    @ViewBuilder let menu: () -> MenuContent
    @State private var hovered = false
    @Environment(\.mMetrics) private var metrics

    var body: some View {
        let mac = metrics.isMac
        let shape = RoundedRectangle(cornerRadius: mac ? 6 : 9)
        HStack(spacing: 0) {
            if active && !mac {
                MMenu { menu() } label: { label(chevron: true) }
                    .buttonStyle(.plain)
                    .accessibilityLabel(title).accessibilityHint("Shows the document menu")
                    .accessibilityAddTraits(.isSelected).accessibilityIdentifier(identifier)
            } else {
                Button(action: select) { label(chevron: false) }.buttonStyle(.plain)
                    .accessibilityLabel(title).accessibilityIdentifier(identifier)
                    .accessibilityAddTraits(active ? .isSelected : [])
            }
            // On iPad the button takes room only while it shows, so a narrow tab keeps more of its title.
            if mac || active || hovered {
                Button(action: close) {
                    Image(systemName: "xmark").font(.system(size: mac ? 9 : 11, weight: .semibold)).foregroundStyle(DS.token.textSecondary)
                        .frame(width: mac ? 20 : 32, height: mac ? 20 : 32)
                        .background(mac && hovered ? DS.token.controlHover : .clear, in: RoundedRectangle(cornerRadius: 5))
                        .contentShape(Rectangle())
                        .mHitOutset()   // 32 pt target: 44 pt hit region on iPad
                }
                .buttonStyle(MPressStyle())
                .opacity(active || hovered ? 1 : 0)
                // An inactive tab hides its close button until hover; VoiceOver and Full Keyboard Access still need it.
                .accessibilityHidden(!(active || hovered))
                .help(mac ? "Close Tab" : "")
                .accessibilityLabel("Close \(title)").accessibilityIdentifier(closeIdentifier)
            }
        }
        .padding(.trailing, 4)
        .frame(width: width, height: mac ? 28 : 44)
        .background {
            Group {
                if active {
                    shape.fill(DS.token.surfaceRaised).overlay(shape.strokeBorder(DS.token.borderSubtle))
                        .shadow(color: .black.opacity(0.08), radius: 0.75, y: 1)
                } else if hovered {
                    shape.fill(DS.token.controlHover)
                }
            }
            .padding(.vertical, mac ? 0 : 4)
        }
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
    }

    private func label(chevron: Bool) -> some View {
        let mac = metrics.isMac
        return HStack(spacing: mac ? 6 : 8) {
            MDocIcon(pdf: pdf, size: mac ? 14 : 16)
                .foregroundStyle(active ? DS.token.textPrimary : DS.token.textSecondary)
            Text(title).mText(active ? (mac ? .macBodyEmphasised : .navigationEmphasised) : (mac ? .macBody : .navigation))
                .foregroundStyle(active ? DS.token.textPrimary : DS.token.textSecondary)
                .lineLimit(1).truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
            if chevron {
                Image(systemName: "chevron.down").font(.system(size: 10, weight: .bold)).frame(width: 12, height: 12)
                    .foregroundStyle(DS.token.textSecondary)
            }
        }
        .padding(.leading, mac ? 8 : 10)
        .frame(maxHeight: .infinity)
        .contentShape(Rectangle())
    }
}

/// Figma: V3.5/TabOverflow `118:1076`. "All N ▾": 32 pt, `control/active`, radius 8, Caption/Emphasis. Opens the
/// list of every open tab.
struct MTabOverflowLabel: View {
    let count: Int
    @Environment(\.mMetrics) private var metrics
    var body: some View {
        let mac = metrics.isMac
        HStack(spacing: 4) {
            Text(mac ? (count == 1 ? "1 tab" : "\(count) tabs") : "All \(count)").mText(.captionEmphasis).foregroundStyle(DS.token.textPrimary)
            Image(systemName: "chevron.down").font(.system(size: 10, weight: .bold)).frame(width: 12, height: 12)
                .foregroundStyle(DS.token.textPrimary)
        }
        .padding(.leading, 10).padding(.trailing, 8).frame(height: mac ? 24 : 32)
        .background(DS.token.controlActive, in: RoundedRectangle(cornerRadius: DS.radius.row))
        .frame(height: mac ? 28 : 44).contentShape(Rectangle())
    }
}

// MARK: - Page pill

/// Figma: V3.5/PagePill `117:1018`. "1 / 3" on opaque glass in the bottom-trailing corner, 30 pt visible in a 44 pt
/// target. The zoom ("· 150 %") shows only while the page isn't at fit width; tapping it fits again.
/// Tap the pill: the page strip. Long-press: zoom choices.
struct MPagePill<Menu: View>: View {
    let page: Int
    let count: Int
    let zoomLabel: String
    let showsZoom: Bool
    let fit: () -> Void
    let showPages: () -> Void
    /// What `showPages` does, for VoiceOver and Voice Control.
    var pagesLabel = "Show pages"
    /// Left to right: turns the page by -1 or 1. nil hides the arrows.
    var turn: ((Int) -> Void)? = nil
    @ViewBuilder let menu: () -> Menu

    var body: some View {
        HStack(spacing: 0) {
            if let turn { PageTurnButton(delta: -1, enabled: page > 1) { turn(-1) }.padding(.leading, -10).padding(.trailing, 2) }
            Text("\(page) / \(count)").mText(.caption).monospacedDigit().foregroundStyle(DS.token.textPrimary)
                // A plain text element with the old status strip's identifier (UI tests and VoiceOver read it).
                .accessibilityRepresentation { Text("Page \(page) of \(count)").accessibilityIdentifier("currentPageLabel") }
                .allowsHitTesting(false)   // the button behind it takes the touch
            // Only there while it shows: an invisible button would lie over the page number (VoiceOver, Voice Control).
            if showsZoom {
                Button(action: fit) {
                    HStack(spacing: 5) { Text("·"); Text(zoomLabel).monospacedDigit() }.mText(.caption)
                        .foregroundStyle(DS.token.textSecondary)
                        .fixedSize().padding(.leading, 5)
                        // Each number at its full width at once: while its width animated, "200%" was drawn as "…".
                        .transaction { $0.animation = nil }
                        .mHitOutset()   // 30 pt pill text: 44 pt hit region on iPad
                }
                .buttonStyle(.plain)
                .accessibilityLabel(EditorZoom.wholeTitle).accessibilityValue(zoomLabel).accessibilityIdentifier("fitWidthButton")
                .zIndex(1)   // over the chevron's larger hit region
                .transition(DS.motion.fade)
            }
            // The pill's button for VoiceOver and Voice Control; the one behind the pill does the same everywhere else.
            Button(action: showPages) {
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold)).frame(width: 12, height: 12)
                    .foregroundStyle(DS.token.textSecondary).padding(.leading, 6)
                    .mHitOutset()
            }
            .buttonStyle(.plain)
            .accessibilityLabel(pagesLabel).accessibilityIdentifier("pagePillButton")
            if let turn { PageTurnButton(delta: 1, enabled: page < count) { turn(1) }.padding(.leading, 2).padding(.trailing, -8) }
        }
        .mTypeRole(.toolbar)
        .padding(.leading, 12).padding(.trailing, 10).frame(height: 30)
        // A button like the one at the arrow, and no tap gesture around both: the number missed a tap after a jump (seen in a
        // UI test). In front of the pill's fill, which would take the touch.
        .background {
            Button(action: showPages) { Color.clear.contentShape(Rectangle()) }
                .buttonStyle(.plain).padding(.vertical, -7).accessibilityHidden(true)   // 44 pt high
        }
        .mGlass(in: Capsule(), opaque: true)   // it lies on ink and photos
        .frame(height: 44)
        .contentShape(Rectangle())
        .contextMenu { menu() }
        .accessibilityElement(children: .contain)
        .animation(DS.motion.quick, value: showsZoom)
    }
}

/// The arrows beside the page number while pages go from left to right: they show which way the pages go, and turn them
/// also when a finger draws.
struct PageTurnButton: View {
    let delta: Int
    let enabled: Bool
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: delta < 0 ? "chevron.left" : "chevron.right").mText(.calloutMedium)
                .foregroundStyle(DS.token.textPrimary).opacity(enabled ? 1 : 0.35)
                .frame(width: 36, height: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain).disabled(!enabled)
        .accessibilityLabel(delta < 0 ? "Previous page" : "Next page")
        .accessibilityIdentifier(delta < 0 ? "previousPageButton" : "nextPageButton")
    }
}

// MARK: - Banner

/// Figma: V3.5/Banner `119:1266`. A full-width strip under the toolbar: 18 pt icon, Callout message, an accent text
/// action and (for the recoverable kinds) a 16 pt dismiss. Copy states the situation and the action only.
struct MBanner: View {
    enum Kind { case warning, critical, neutral }

    let kind: Kind
    let symbol: String
    var iconAsset: String? = nil
    var minHeight: CGFloat? = nil
    let message: String
    var actionTitle: String? = nil
    var actionIdentifier = ""
    var action: () -> Void = {}
    var dismissLabel = "Dismiss"
    var dismiss: (() -> Void)? = nil
    @Environment(\.mStroke) private var stroke

    var body: some View {
        HStack(spacing: 10) {
            Group {
                if let iconAsset {
                    WSAsset(iconAsset)
                } else {
                    Image(systemName: symbol).font(.system(size: 15, weight: .medium))
                }
            }
            .frame(width: 18, height: 18)
            .foregroundStyle(iconColor).accessibilityHidden(true)
            Text(message).mText(.callout).foregroundStyle(DS.token.textPrimary)
                .frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true)
            if let actionTitle {
                Button(actionTitle, action: action).buttonStyle(MPressStyle())
                    .mText(.calloutMedium).foregroundStyle(DS.token.accentBlue)
                    .padding(.horizontal, 10).padding(.vertical, 6).mHitOutset()
                    .accessibilityIdentifier(actionIdentifier)
            }
            if let dismiss {
                Button(action: dismiss) {
                    Image(systemName: "xmark").font(.system(size: 12, weight: .semibold)).foregroundStyle(DS.token.textSecondary)
                        .frame(width: 16, height: 16)
                }
                .buttonStyle(MPressStyle()).mHitOutset().accessibilityLabel(dismissLabel)
            }
        }
        .padding(.leading, 16).padding(.trailing, 12).padding(.vertical, 8)
        .frame(maxWidth: .infinity, minHeight: minHeight)
        .background(fill)
        .overlay(alignment: .bottom) { DS.token.borderSeparator.frame(height: stroke.hairlineWidth) }
        .accessibilityElement(children: .contain)
    }

    private var fill: Color {
        switch kind {
        case .warning: DS.token.bannerWarningFill
        case .critical: DS.token.bannerCriticalFill
        case .neutral: DS.token.bannerNeutralFill
        }
    }
    private var iconColor: Color {
        switch kind {
        case .warning: MTagBadge.Palette.orange   // Figma: the warning icon uses the tag orange; there is no orange token
        case .critical: DS.token.accentRed
        case .neutral: DS.token.textSecondary
        }
    }
}

/// Free space on the device, for the "storage is full" banner. Below 200 MB (see `DeviceStorage` in MarginCore) a
/// large PDF or a burst of edits can fail.
enum DeviceFreeSpace {
    static func isNearlyFull() -> Bool {
        let url = URL.documentsDirectory
        guard let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]),
              let free = values.volumeAvailableCapacityForImportantUsage else { return false }
        return MarginCore.DeviceStorage.isNearlyFull(freeBytes: free)
    }
}
